using System.Collections.Concurrent;
using VocalFlow.Core;
using Xunit;

namespace VocalFlow.CoreTests;

public class PandaBackendTests
{
    [Fact]
    public void Routes()
    {
        var secure = new PandaBackend(new Uri("https://api.example.com"));
        Assert.Equal("wss://api.example.com/panda/listen", secure.ListenUri.ToString());
        Assert.Equal("https://api.example.com/panda/polish", secure.PolishUri.ToString());
        Assert.Equal("https://api.example.com/panda/models", secure.ModelsUri.ToString());

        var local = new PandaBackend(new Uri("http://localhost:3000"));
        Assert.Equal("ws://localhost:3000/panda/listen", local.ListenUri.ToString());
        Assert.Equal("https://superapi.subspace.money/", PandaBackend.DefaultBaseUrl + "/");
    }

    [Theory]
    [InlineData("http://localhost:3000", "http://localhost:3000/")]
    [InlineData("http://127.0.0.1:3000/", "http://127.0.0.1:3000/")]
    [InlineData(" https://staging.example.com ", "https://staging.example.com/")]
    [InlineData("http://example.com", null)]        // plain http only on this machine
    [InlineData("http://192.168.1.5:3000", null)]
    [InlineData("ftp://localhost", null)]
    [InlineData("localhost:3000", null)]
    [InlineData("", null)]
    [InlineData(null, null)]
    public void ServerOverride(string? raw, string? expected)
        => Assert.Equal(expected, PandaBackend.ParseBaseUrl(raw)?.ToString());

    [Fact]
    public async Task TokenComesFromTheAccount()
    {
        var backend = new PandaBackend(new Uri("https://api.example.com"));
        Assert.Null(await backend.TokenAsync());
        backend.Configure(() => Task.FromResult<string?>("tok-1"));
        Assert.Equal("tok-1", await backend.TokenAsync());
        Assert.False(backend.IsSignedIn);
        backend.SetSignedIn(true);
        Assert.True(backend.IsSignedIn);
        var asked = false;
        backend.SignInNeeded += () => asked = true;
        backend.RaiseSignInNeeded();
        Assert.True(asked);
    }
}

public class LlmServiceTests
{
    private readonly StubServer _server = new();
    private readonly LlmService _llm;

    public LlmServiceTests()
    {
        var backend = new PandaBackend(new Uri("https://api.test"));
        backend.Configure(() => Task.FromResult<string?>("user-token"));
        _llm = new LlmService(backend, _server) { RetryDelay = TimeSpan.Zero };
        // Not a GraphQL call: the stub files it under the empty operation name.
        _server.Responses[""] = (200, """{"choices":[{"message":{"content":"<think>hmm</think>Hello, world."}}]}""");
    }

    [Fact]
    public async Task ChatGoesToPandasServerWithTheLoginToken()
    {
        var answer = await _llm.ChatAsync(new[] { new ChatMessage("user", "hi") }, temperature: 0.3);
        Assert.Equal("Hello, world.", answer);

        var call = Assert.Single(_server.Calls);
        Assert.Equal("https://api.test/panda/polish", call.Url.ToString());
        Assert.Equal("Bearer user-token", call.Header("Authorization"));
        Assert.Equal(0.3, call.Body["temperature"]!.GetValue<double>());
        Assert.Equal("hi", call.Body["messages"]![0]!["content"]!.GetValue<string>());
        // The server picks the model; the app sends no model and no provider key.
        Assert.Null(call.Body["model"]);
        // Meeting notes and chat keep the model's thinking.
        Assert.Null(call.Body["reasoning"]);
    }

    [Fact]
    public async Task DictationPolishSendsTheSystemPrompt()
    {
        await _llm.ProcessTextAsync("teh text", new LlmProcessingOptions { FixSpelling = true });
        var messages = _server.Calls.Single().Body["messages"]!.AsArray();
        Assert.Equal(new[] { "system", "user" }, messages.Select(m => m!["role"]!.GetValue<string>()));
        Assert.Equal("teh text", messages[1]!["content"]!.GetValue<string>());
        Assert.Equal(0, _server.Calls.Single().Body["temperature"]!.GetValue<double>());
        // Dictation asks for no thinking: it cost ~2.5 s of a ~3.4 s clean-up on production.
        Assert.False(_server.Calls.Single().Body["reasoning"]!.GetValue<bool>());
    }

    [Fact]
    public async Task NoStepsMeansNoCall()
    {
        Assert.Equal("as said", await _llm.ProcessTextAsync("as said", new LlmProcessingOptions()));
        Assert.Empty(_server.Calls);
    }

    [Fact]
    public async Task ServerErrorIsRetriedOnce()
    {
        _server.Responses[""] = (503, "busy");
        var error = await Assert.ThrowsAsync<ApiException>(() => _llm.ChatAsync(new[] { new ChatMessage("user", "hi") }));
        Assert.Equal(2, _server.Calls.Count);
        Assert.Equal("Server error (503). Try again shortly.", error.UserMessage);
    }

    [Fact]
    public async Task SignedOut()
    {
        var signedOut = new LlmService(new PandaBackend(new Uri("https://api.test")), _server);
        var error = await Assert.ThrowsAsync<ApiException>(() => signedOut.ChatAsync(new[] { new ChatMessage("user", "hi") }));
        Assert.Equal(ApiException.Kind.SignedOut, error.ErrorKind);
        Assert.Empty(_server.Calls);
    }

    [Fact]
    public void ASessionThatEndedTellsTheUserToSignIn()
        => Assert.Equal("Your AgentPanda session ended (401). Please sign in again.", ApiException.Http(401, null).UserMessage);

    [Fact]
    public void PromptAssembly()
    {
        var prompt = LlmService.BuildSystemPrompt(new LlmProcessingOptions
        {
            CodeMix = "Hinglish", FixGrammar = true, TargetLanguage = "French", CustomPrompt = "  be formal ",
        });
        Assert.StartsWith("be formal\n\nProcess the following text by applying these steps in order:\n1. The input is in Hinglish.", prompt);
        Assert.Contains("\n2. Fix any grammar mistakes.", prompt);
        Assert.Contains("\n3. Translate the entire text to French.", prompt);
        Assert.EndsWith("\n\nReturn only the final processed text with no explanation.", prompt);
        Assert.Null(LlmService.BuildSystemPrompt(new LlmProcessingOptions { CustomPrompt = "  " }));
    }
}

public class ModelsTests
{
    [Fact]
    public async Task ModelsComeFromPandasServerGroupedByName()
    {
        var server = new StubServer();
        server.Responses[""] = (200, """
            {"stt":[
              {"name":"nova-3","canonical_name":"nova-3-general","streaming":true,"languages":["en","de"]},
              {"name":"nova-3","canonical_name":"nova-3-general","streaming":false,"languages":["en-US"]},
              {"name":"whisper","canonical_name":"whisper-large","streaming":false,"languages":["en"]}
            ]}
            """);
        var backend = new PandaBackend(new Uri("https://api.test"));
        backend.Configure(() => Task.FromResult<string?>("tok"));
        var models = await new DeepgramService(backend, server).FetchModelsAsync();
        var model = Assert.Single(models);
        Assert.Equal("nova-3-general", model.CanonicalName);
        Assert.Equal(new[] { "de", "en", "en-US", "multi" }, model.Languages);
        var call = server.Calls.Single();
        Assert.Equal("https://api.test/panda/models", call.Url.ToString());
        Assert.Equal("Bearer tok", call.Header("Authorization"));
    }
}

/// <summary>
/// Push-to-talk streams against a local fake <c>/panda/listen</c> (port of the Mac's DictationStreamTests):
/// buffering before the socket opens, the close signal after the audio, retry, timeouts, overlapping presses.
/// </summary>
public class DictationStreamTests : IDisposable
{
    private readonly FakeListenServer _server = new();
    private readonly DeepgramService _service;
    private readonly ConcurrentQueue<string> _errors = new();

    /// <summary>0.1 s of 16-kHz mono Int16 audio: 3,200 bytes.</summary>
    private static byte[] Chunk() => new byte[3_200];

    public DictationStreamTests()
    {
        _service = new DeepgramService(new PandaBackend(_server.BaseUri));
        _service.OnConnectionError = _errors.Enqueue;
    }

    public void Dispose() => _server.Dispose();

    private DictationStream Press(int chunks)
    {
        var stream = _service.BeginSession();
        _service.Connect(stream, "token", "nova-3", "en", new[] { "AgentPanda", " " });
        for (var i = 0; i < chunks; i++) _service.SendAudio(Chunk(), stream);
        return stream;
    }

    /// <summary>Releases the key and waits for the words.</summary>
    private Task<string> Release(DictationStream stream, int seconds = 10)
        => _service.CloseStreamAsync(stream).WaitAsync(TimeSpan.FromSeconds(seconds));

    [Fact]
    public async Task ReleasingBeforeTheSocketOpensKeepsEveryWord()
    {
        _server.OpenDelay = TimeSpan.FromSeconds(0.8); // the server's sign-in check is slow
        var stream = Press(10);
        // All 32,000 bytes reach the server before the close signal, not after it.
        Assert.Equal("bytes 32000", await Release(stream));
        Assert.Empty(_errors);
    }

    [Fact]
    public async Task TheSocketCarriesTheTokenAndDeepgramsParameters()
    {
        Assert.Equal("bytes 3200", await Release(Press(1)));
        _server.RequestLines.TryPeek(out var line);
        Assert.StartsWith("GET /panda/listen?encoding=linear16&sample_rate=16000&channels=1&model=nova-3&language=en&punctuate=true&interim_results=true&keyterm=AgentPanda ", line);
        _server.AuthorizationHeaders.TryPeek(out var auth);
        Assert.Equal("Bearer token", auth);
    }

    [Fact]
    public async Task AudioDuringAnOpenSocketAlsoArrives()
    {
        var stream = Press(3);
        await Task.Delay(500); // open by now
        for (var i = 0; i < 2; i++) _service.SendAudio(Chunk(), stream);
        Assert.Equal("bytes 16000", await Release(stream));
    }

    [Fact]
    public async Task TheFinalizedResultIsDeliveredWithoutWaitingForTheClose()
    {
        _server.Behaviour = FakeListenServer.Mode.FinalizeFirst;
        var stream = Press(4);
        await Task.Delay(400); // open by now
        var started = DateTime.UtcNow;
        Assert.Equal("bytes 12800", await Release(stream));
        Assert.True(DateTime.UtcNow - started < TimeSpan.FromSeconds(1.5), "the 3 s close is not waited for");
    }

    [Fact]
    public async Task AFailedHandshakeIsRetriedWithTheBufferedAudio()
    {
        _server.RejectHandshakes = 1;
        var stream = Press(5);
        Assert.Equal("bytes 16000", await Release(stream));
        Assert.Equal(2, _server.Handshakes);
        Assert.Empty(_errors);
    }

    [Fact]
    public async Task GivesUpAfterOneRetryAndSaysSo()
    {
        _server.RejectHandshakes = 10;
        var stream = Press(5);
        Assert.Equal("", await Release(stream));
        Assert.Equal(DeepgramService.MaxAttempts, _server.Handshakes);
        var error = Assert.Single(_errors);
        Assert.Equal("Dictation: AgentPanda's server couldn't check your sign-in. Try again in a moment.", error);
    }

    [Fact]
    public async Task UnreachableServerSaysSo()
    {
        _server.Dispose(); // nothing listens on the port any more
        var stream = Press(1);
        Assert.Equal("", await Release(stream));
        Assert.StartsWith("Dictation: couldn't reach AgentPanda's server", Assert.Single(_errors));
    }

    [Fact]
    public async Task ANewPressDoesntCutOffTheOneStillFinishing()
    {
        _server.OpenDelay = TimeSpan.FromSeconds(0.5);
        var first = Press(5);
        var firstWords = _service.CloseStreamAsync(first);
        await Task.Delay(50); // the key-up runs before the next key-down
        var second = Press(3); // pressed again while the first is still on its way
        Assert.Equal("bytes 9600", await Release(second));
        Assert.Equal("bytes 16000", await firstWords.WaitAsync(TimeSpan.FromSeconds(10)));
    }

    [Fact]
    public async Task CancelEndsAWaitingRelease()
    {
        _server.OpenDelay = TimeSpan.FromSeconds(1.5);
        var stream = Press(2);
        var words = _service.CloseStreamAsync(stream);
        await Task.Delay(200);
        _service.Cancel(stream);
        Assert.Equal("", await words.WaitAsync(TimeSpan.FromSeconds(5)));
    }

    [Fact]
    public async Task AHungSocketStillDeliversTheLastGuess()
    {
        _service.FinishTimeout = TimeSpan.FromSeconds(0.6);
        _server.Behaviour = FakeListenServer.Mode.InterimOnly;
        var stream = Press(2);
        await Task.Delay(400); // open by now
        Assert.Equal("a last guess", await Release(stream, seconds: 5));
    }

    [Fact]
    public async Task LiveTextFollowsTheLatestPress()
    {
        var partials = new ConcurrentQueue<string>();
        _service.OnPartialTranscript = partials.Enqueue;
        Assert.Equal("bytes 6400", await Release(Press(2)));
        Assert.Contains("bytes 6400", partials);
    }
}
