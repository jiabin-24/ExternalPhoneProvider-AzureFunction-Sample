using System.Net;
using System.Text;
using Azure.Core;
using Epp.Otp.Providers;
using Xunit;

namespace Epp.Otp.Tests;

public class AliyunRelayProviderTests
{
    [Fact]
    public async Task UsesManagedIdentityForTheConfiguredApiScope()
    {
        string? identityId = "unset";
        string[]? scopes = null;
        var provider = new AliyunRelayProvider(id =>
        {
            identityId = id;
            return new TestTokenCredential((context, _) =>
            {
                scopes = context.Scopes;
                return ValueTask.FromResult(new AccessToken("access-token", DateTimeOffset.UtcNow.AddMinutes(10)));
            });
        });
        var credentials = await provider.FetchCredentialsAsync(new AppConfig
        {
            ProviderScope = "api://relay/.default",
        });
        Assert.Null(identityId);
        Assert.Equal(new[] { "api://relay/.default" }, scopes);
        Assert.Equal("access-token", credentials.AccessToken);
        await Assert.ThrowsAsync<InvalidOperationException>(() => provider.FetchCredentialsAsync(new AppConfig()));
    }

    [Theory]
    [InlineData(200, "{\"status\":\"accepted\"}", 200)]
    [InlineData(200, "{\"status\":\"other\"}", 502)]
    [InlineData(401, "{\"error\":\"unauthorized\"}", 502)]
    [InlineData(429, "{\"error\":\"throttled\"}", 429)]
    [InlineData(503, "{\"status\":\"accepted\"}", 502)]
    public async Task RequiresAnExplicitSuccessfulRelayResponse(int status, string body, int expected)
    {
        using var client = new HttpClient(new Handler(status, body));
        var provider = new AliyunRelayProvider();
        var result = await provider.SendOtpAsync("sms", "https://relay.example/send",
            new OtpDelivery("+8613800138000", "message", "sms", "id", "correlation", null, "001234"),
            new ProviderCredentials("oauth", AccessToken: "token"), new TestEnv(), client, 1500);
        Assert.Equal(expected, PhoneProviderBase.ToEndpointHttpStatus(result));
    }

    [Theory]
    [InlineData("voice", "https://relay.example/send", "123456")]
    [InlineData("sms", "http://relay.example/send", "123456")]
    [InlineData("sms", "https://relay.example/send", null)]
    public async Task InvalidRequestsNeverReachTheRelay(string channel, string endpoint, string? otp)
    {
        var handler = new Handler(200, "{\"status\":\"accepted\"}");
        using var client = new HttpClient(handler);
        var error = await Assert.ThrowsAsync<PhoneProviderBase.ProviderSendException>(() =>
            new AliyunRelayProvider().SendOtpAsync(channel, endpoint,
                new OtpDelivery("+8613800138000", "message", channel, "id", "correlation", null, otp),
                new ProviderCredentials("oauth", AccessToken: "token"), new TestEnv(), client, 1500));
        Assert.Equal(502, error.StatusCode);
        Assert.Equal(0, handler.Calls);
    }

    private sealed class Handler(int status, string body) : HttpMessageHandler
    {
        public int Calls { get; private set; }
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            Calls++;
            return Task.FromResult(new HttpResponseMessage((HttpStatusCode)status)
            {
                Content = new StringContent(body, Encoding.UTF8, "application/json"),
            });
        }
    }

    private sealed class TestTokenCredential(
        Func<TokenRequestContext, CancellationToken, ValueTask<AccessToken>> acquire) : TokenCredential
    {
        public override AccessToken GetToken(TokenRequestContext requestContext, CancellationToken cancellationToken) =>
            acquire(requestContext, cancellationToken).GetAwaiter().GetResult();

        public override ValueTask<AccessToken> GetTokenAsync(
            TokenRequestContext requestContext, CancellationToken cancellationToken) =>
            acquire(requestContext, cancellationToken);
    }
}
