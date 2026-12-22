namespace Epp.Otp;

public sealed class AppConfig
{
    public string? DecryptionKeyPem { get; init; }
    public string? ExpectedKeyId { get; init; }
    public string? ProviderName { get; init; }
    public string? ProviderSmsEndpoint { get; init; }
    public string? ProviderVoiceEndpoint { get; init; }
    public string? ProviderAuthMode { get; init; }
    public string? ProviderTenantId { get; init; }
    public string? ProviderScope { get; init; }
    public string? OutboundClientId { get; init; }
    public string? OutboundManagedIdentityClientId { get; init; }
    // Keep the raw value; SendOtp owns timeout normalization.
    public string? ProviderTimeoutMs { get; init; }
    public string[] EvaluationUsers { get; init; } = [];

    public bool IsEvaluationUser(string phoneNumber)
    {
        if (EvaluationUsers.Contains(phoneNumber, StringComparer.Ordinal)) return true;
        var nationalNumbers = EvaluationUsers.Where(number =>
            number.Length == 11 && number.All(char.IsAsciiDigit));
        if (!nationalNumbers.Any()) return false;

        var nationalNumber = PhoneNumberHelper.GetNationalNumber(phoneNumber);
        return nationalNumber is not null && nationalNumbers.Contains(nationalNumber, StringComparer.Ordinal);
    }

    internal static string? ReadProviderName(IEnv env) => env.Get("EPP_PROVIDER_NAME")?.Trim().ToLowerInvariant();

    public static AppConfig Read(IEnv env) => new()
    {
        DecryptionKeyPem = env.Get("EPP_DECRYPTION_KEY_PEM"),
        ExpectedKeyId = env.Get("EPP_ENCRYPTION_KEY_ID"),
        ProviderName = ReadProviderName(env),
        ProviderSmsEndpoint = env.Get("EPP_PROVIDER_SMS_ENDPOINT"),
        ProviderVoiceEndpoint = env.Get("EPP_PROVIDER_VOICE_ENDPOINT"),
        ProviderAuthMode = env.Get("EPP_PROVIDER_AUTH_MODE")?.Trim(),
        ProviderTenantId = env.Get("EPP_PROVIDER_TENANT_ID")?.Trim(),
        ProviderScope = env.Get("EPP_PROVIDER_SCOPE")?.Trim(),
        OutboundClientId = env.Get("EPP_OUTBOUND_CLIENT_ID")?.Trim(),
        OutboundManagedIdentityClientId = env.Get("EPP_OUTBOUND_MI_CLIENT_ID")?.Trim(),
        ProviderTimeoutMs = env.Get("EPP_PROVIDER_TIMEOUT_MS"),
        EvaluationUsers = (env.Get("EvaluationUsers") ?? string.Empty)
            .Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries),
    };
}