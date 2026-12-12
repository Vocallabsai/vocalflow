namespace VocalFlow.Core;

/// <summary>Plain preferences (settings.json on Windows). Keeps Core free of the file store so tests can use memory.</summary>
public interface IKeyValueStore
{
    string? GetString(string key);
    /// <summary>null removes the key.</summary>
    void SetString(string key, string? value);
}

/// <summary>Secrets (the DPAPI-encrypted credentials.json on Windows).</summary>
public interface ISecretStore
{
    void Store(string key, string value);
    string? Retrieve(string key);
    void Delete(string key);
}
