using System.Diagnostics;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace VocalFlow.Core;

/// <summary>
/// The post-processing steps to apply to a transcript. Null/empty fields are disabled.
/// </summary>
public sealed class LlmProcessingOptions
{
    public string? CodeMix { get; init; }        // null = disabled; value = mix type e.g. "Hinglish"
    public bool FixSpelling { get; init; }
    public bool FixGrammar { get; init; }
    public string? TargetLanguage { get; init; } // null = disabled; value = e.g. "French"
    public string? CustomPrompt { get; init; }   // null/empty = disabled

    // Note: the focus-words dictionary is intentionally NOT an LLM step. It's applied
    // deterministically in code (see FocusWordsDictionary) after any LLM processing, so a
    // dictionary-only config does not trigger an LLM call.

    public bool HasAnyStep
    {
        get
        {
            if (CodeMix != null || FixSpelling || FixGrammar || TargetLanguage != null) return true;
            return !string.IsNullOrWhiteSpace(CustomPrompt);
        }
    }
}

/// <summary>One chat message for <see cref="LlmService.ChatAsync"/>.</summary>
public sealed record ChatMessage(
    [property: JsonPropertyName("role")] string Role,
    [property: JsonPropertyName("content")] string Content);

/// <summary>
/// AI Polish and meeting notes. Every call goes to AgentPanda's server (<c>/panda/polish</c>), which answers
/// with DeepSeek on OpenRouter; the app sends the user's login token, never an API key or a model.
/// Port of the macOS LLMService.
/// </summary>
public sealed class LlmService
{
    private static readonly HttpClient SharedHttp = new() { Timeout = Timeout.InfiniteTimeSpan };

    /// <summary>Per-request timeout for dictation clean-up.</summary>
    public TimeSpan RequestTimeout { get; set; } = TimeSpan.FromSeconds(90);

    /// <summary>Delay before the single retry on 429/5xx / network blips.</summary>
    public TimeSpan RetryDelay { get; set; } = TimeSpan.FromMilliseconds(250);

    private readonly PandaBackend _backend;
    private readonly HttpClient _http;

    public LlmService(PandaBackend? backend = null, HttpMessageHandler? handler = null)
    {
        _backend = backend ?? PandaBackend.Shared;
        _http = handler == null ? SharedHttp : new HttpClient(handler, disposeHandler: false) { Timeout = Timeout.InfiniteTimeSpan };
    }

    /// <summary>Dictation clean-up: the system prompt the options call for, then the transcript.</summary>
    public Task<string> ProcessTextAsync(string text, LlmProcessingOptions options)
    {
        var systemPrompt = BuildSystemPrompt(options);
        if (systemPrompt == null) return Task.FromResult(text);
        // No thinking: it makes the model spend seconds and most of its tokens on a one-line fix.
        return CompleteAsync(new[]
        {
            new ChatMessage("system", systemPrompt),
            new ChatMessage("user", text),
        }, temperature: 0, RequestTimeout, reasoning: false);
    }

    /// <summary>General-purpose chat completion (meeting notes). The caller owns the whole prompt.</summary>
    public Task<string> ChatAsync(IReadOnlyList<ChatMessage> messages, double temperature = 0.2, TimeSpan? timeout = null)
        => CompleteAsync(messages, temperature, timeout ?? TimeSpan.FromSeconds(180));

    /// <summary><paramref name="reasoning"/> false asks AgentPanda's server to turn the model's thinking off; null keeps its default.</summary>
    private async Task<string> CompleteAsync(IReadOnlyList<ChatMessage> messages, double temperature, TimeSpan timeout,
                                             bool? reasoning = null)
    {
        var token = await _backend.TokenAsync().ConfigureAwait(false) ?? throw ApiException.SignedOut();
        string json;
        try { json = JsonSerializer.Serialize(new PolishRequest(messages, temperature, reasoning)); }
        catch { throw ApiException.Encoding(); }
        return await SendAsync(token, json, timeout, allowRetry: true).ConfigureAwait(false);
    }

    /// <summary>
    /// Pure prompt assembly. Deterministic given options; returns null when no steps are enabled.
    /// </summary>
    public static string? BuildSystemPrompt(LlmProcessingOptions options)
    {
        if (!options.HasAnyStep) return null;

        var instructions = new List<string>();
        int step = 1;

        if (options.CodeMix is { } mixType)
        {
            instructions.Add($"{step}. The input is in {mixType}. Transliterate any non-Roman script (such as Devanagari, Tamil, etc.) to Roman script. Keep English words as-is. Do not translate — preserve the original meaning in mixed form.");
            step++;
        }
        if (options.FixSpelling)
        {
            instructions.Add($"{step}. Fix any spelling mistakes. Do not change meaning or structure.");
            step++;
        }
        if (options.FixGrammar)
        {
            instructions.Add($"{step}. Fix any grammar mistakes. Do not change meaning or add content.");
            step++;
        }
        if (options.TargetLanguage is { } lang)
        {
            instructions.Add($"{step}. Translate the entire text to {lang}. Every word must be in {lang}.");
        }

        string? stepsBlock = instructions.Count == 0
            ? null
            : "Process the following text by applying these steps in order:\n" + string.Join("\n", instructions);

        var trimmedCustom = options.CustomPrompt?.Trim() ?? "";
        string? customBlock = trimmedCustom.Length == 0 ? null : trimmedCustom;

        var blocks = new[] { customBlock, stepsBlock, "Return only the final processed text with no explanation." }
            .Where(b => b != null);
        return string.Join("\n\n", blocks);
    }

    private async Task<string> SendAsync(string token, string json, TimeSpan timeout, bool allowRetry)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, _backend.PolishUri);
        request.Headers.TryAddWithoutValidation("Authorization", $"Bearer {token}");
        request.Content = new StringContent(json, System.Text.Encoding.UTF8, "application/json");

        int status;
        string data;
        try
        {
            using var cts = new CancellationTokenSource(timeout);
            using var response = await _http.SendAsync(request, cts.Token).ConfigureAwait(false);
            data = await response.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false);
            status = (int)response.StatusCode;
        }
        catch (Exception e) when (allowRetry)
        {
            Debug.WriteLine($"[llm] retrying /panda/polish after network error: {e.Message}");
            await Task.Delay(RetryDelay).ConfigureAwait(false);
            return await SendAsync(token, json, timeout, allowRetry: false).ConfigureAwait(false);
        }
        catch (Exception e)
        {
            throw ApiException.Network(e is OperationCanceledException ? "the request timed out" : e.Message);
        }

        if (status < 200 || status >= 300)
        {
            Debug.WriteLine($"[llm] /panda/polish HTTP {status}: {data}");
            if (allowRetry && (status == 429 || (status >= 500 && status < 600)))
            {
                await Task.Delay(RetryDelay).ConfigureAwait(false);
                return await SendAsync(token, json, timeout, allowRetry: false).ConfigureAwait(false);
            }
            throw ApiException.Http(status, data);
        }

        ChatResponse? root;
        try { root = JsonSerializer.Deserialize<ChatResponse>(data); }
        catch { throw ApiException.Decoding(); }
        var result = root?.Choices is { Count: > 0 } ch ? ch[0].Message?.Content : null;
        if (string.IsNullOrEmpty(result)) throw ApiException.Decoding();
        return StripReasoning(result);
    }

    /// <summary>
    /// Strip reasoning/thinking blocks some models emit inline. Handles &lt;think&gt;, &lt;thinking&gt;,
    /// and &lt;reasoning&gt; tags (case-insensitive). For an unbalanced opener, keep only text after
    /// the last opening tag.
    /// </summary>
    public static string StripReasoning(string text)
    {
        string[] tags = { "think", "thinking", "reasoning" };
        var output = text;
        foreach (var tag in tags)
        {
            var pattern = $"<\\s*{tag}\\s*>[\\s\\S]*?<\\s*/\\s*{tag}\\s*>";
            output = Regex.Replace(output, pattern, "", RegexOptions.IgnoreCase);

            var openPattern = $"<\\s*{tag}\\s*>";
            var matches = Regex.Matches(output, openPattern, RegexOptions.IgnoreCase);
            if (matches.Count > 0)
            {
                var last = matches[^1];
                output = output[(last.Index + last.Length)..];
            }
        }
        return output.Trim();
    }

    // MARK: - DTOs

    private sealed record PolishRequest(
        [property: JsonPropertyName("messages")] IReadOnlyList<ChatMessage> Messages,
        [property: JsonPropertyName("temperature")] double Temperature,
        [property: JsonPropertyName("reasoning"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] bool? Reasoning);

    private sealed class ChatResponse
    {
        [JsonPropertyName("choices")] public List<Choice>? Choices { get; set; }
    }

    private sealed class Choice
    {
        [JsonPropertyName("message")] public Message? Message { get; set; }
    }

    private sealed class Message
    {
        [JsonPropertyName("content")] public string? Content { get; set; }
    }
}
