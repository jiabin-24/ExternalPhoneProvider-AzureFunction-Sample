using System.Net;
using System.Net.Http.Json;
using System.Text.Json.Serialization;
using Azure.Core;
using Azure.Identity;
using Microsoft.Extensions.Logging;

namespace Epp.Otp.Providers;

public sealed class AliyunRelayProvider : PhoneProviderBase
{
    private readonly Func<string?, TokenCredential> _createIdentity;
    private readonly object _gate = new();
    private TokenCredential? _identity;
    private string? _identityClientId;

    public AliyunRelayProvider() : this(clientId => string.IsNullOrEmpty(clientId)
        ? new ManagedIdentityCredential()
        : new ManagedIdentityCredential(clientId))
    {
    }

    internal AliyunRelayProvider(Func<string?, TokenCredential> createIdentity) =>
        _createIdentity = createIdentity;

    public override string Name => "aliyun-relay";
    public override string AuthenticationMode => "oauth";

    public override async Task<ProviderCredentials> FetchCredentialsAsync(
        AppConfig config, CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(config.ProviderScope))
            throw CredentialTokenService.Unavailable();

        TokenCredential identity;
        lock (_gate)
        {
            var clientId = string.IsNullOrWhiteSpace(config.OutboundManagedIdentityClientId)
                ? null : config.OutboundManagedIdentityClientId;
            if (_identity is null || _identityClientId != clientId)
            {
                _identity = _createIdentity(clientId);
                _identityClientId = clientId;
            }
            identity = _identity;
        }

        var token = await identity.GetTokenAsync(
            new TokenRequestContext([config.ProviderScope]), cancellationToken).ConfigureAwait(false);
        if (string.IsNullOrWhiteSpace(token.Token) || token.ExpiresOn <= DateTimeOffset.UtcNow)
            throw CredentialTokenService.Unavailable();
        return new ProviderCredentials(AuthenticationMode, AccessToken: token.Token);
    }

    public override Task<ProviderResult> SendOtpAsync(
        string channel, string endpoint, OtpDelivery delivery, ProviderCredentials credentials,
        IEnv env, HttpClient client, int timeoutMs, ILogger? logger = null) =>
        SendJsonAsync<RelayResponse>(
            () => CreateRequest(channel, endpoint, delivery, credentials),
            MapResponse, client, timeoutMs, logger);

    private static HttpRequestMessage CreateRequest(
        string channel, string endpoint, OtpDelivery delivery, ProviderCredentials credentials)
    {
        if (channel != "sms" || string.IsNullOrWhiteSpace(delivery.PhoneNumber)
            || string.IsNullOrWhiteSpace(delivery.Otp))
            throw new InvalidOperationException("Aliyun relay requires an SMS recipient and OTP.");
        if (!IsHttpsEndpoint(endpoint) || credentials.Mode != "oauth"
            || string.IsNullOrWhiteSpace(credentials.AccessToken))
            throw new InvalidOperationException("Aliyun relay endpoint or credentials are invalid.");

        var request = new HttpRequestMessage(HttpMethod.Post, endpoint)
        {
            Content = JsonContent.Create(new RelayRequest(
                delivery.PhoneNumber, delivery.Otp, OtpLog.SafeIdentifier(delivery.CorrelationId))),
        };
        request.Headers.Authorization = new("Bearer", credentials.AccessToken);
        return request;
    }

    private static ProviderResult MapResponse(RelayResponse? payload, HttpStatusCode status)
    {
        var accepted = (int)status is >= 200 and < 300 && payload?.Status == "accepted";
        return new ProviderResult(
            accepted ? Outcome.Continue : Outcome.Fail,
            payload?.Status == "accepted",
            accepted || status == HttpStatusCode.TooManyRequests ? (int)status : 502)
        {
            FailureReason = accepted ? null : "relay_rejected",
        };
    }

    private sealed record RelayRequest(
        [property: JsonPropertyName("phoneNumber")] string PhoneNumber,
        [property: JsonPropertyName("otp")] string Otp,
        [property: JsonPropertyName("correlationId")] string? CorrelationId);

    private sealed record RelayResponse([property: JsonPropertyName("status")] string? Status);
}
