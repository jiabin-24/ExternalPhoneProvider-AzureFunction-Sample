using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Epp.Otp.Providers;
using Microsoft.Extensions.Logging;
using Xunit;

namespace Epp.Otp.Tests;

public class AliyunProviderTests
{
    private static TestEnv Settings() => new()
    {
        ["ALIBABA_CLOUD_ACCESS_KEY_ID"] = "test-id",
        ["ALIBABA_CLOUD_ACCESS_KEY_SECRET"] = "test-secret",
        ["ALIYUN_SMS_SIGN_NAME"] = "Test signature",
        ["ALIYUN_SMS_TEMPLATE_CODE"] = "SMS_TEST",
    };

    private static OtpDelivery Delivery() =>
        new("+8613800138000", "Your code is 001234.", "sms", "message-id", "correlation-id", "zh-CN", "001234");

    [Theory]
    [InlineData("+8613800138000", "8613800138000", null)]
    [InlineData("13800138000", "13800138000", "temporary-token")]
    [InlineData("+85291234567", "85291234567", null)]
    [InlineData("+16501234567", "16501234567", null)]
    [InlineData("0016501234567", "16501234567", null)]
    public async Task SendsExactEntraOtpInSignedSendSmsRequest(string phone, string expectedPhone, string? token)
    {
        var env = Settings();
        env["ALIBABA_CLOUD_SECURITY_TOKEN"] = token;
        var provider = new AliyunProvider(env);
        var credentials = await new CredentialTokenService().GetCredentialsAsync(provider, new AppConfig());
        using var handler = new ResponseHandler(request =>
        {
            Assert.Equal(HttpMethod.Post, request.Method);
            Assert.Null(request.Content);
            Assert.Equal("SendSms", Assert.Single(request.Headers.GetValues("x-acs-action")));
            Assert.Equal("2017-05-25", Assert.Single(request.Headers.GetValues("x-acs-version")));
            Assert.Equal("dysmsapi.aliyuncs.com", request.Headers.Host);
            Assert.Equal(token is not null, request.Headers.Contains("x-acs-security-token"));
            if (token is not null) Assert.Equal(token, Assert.Single(request.Headers.GetValues("x-acs-security-token")));

            var rawQuery = request.RequestUri!.OriginalString.Split('?')[1];
            var parameters = rawQuery.Split('&').Select(pair => pair.Split('=', 2))
                .ToDictionary(pair => Uri.UnescapeDataString(pair[0]), pair => Uri.UnescapeDataString(pair[1]));
            Assert.Equal(4, parameters.Count);
            Assert.Equal(expectedPhone, parameters["PhoneNumbers"]);
            Assert.Equal("Test signature", parameters["SignName"]);
            Assert.Equal("SMS_TEST", parameters["TemplateCode"]);
            using var template = JsonDocument.Parse(parameters["TemplateParam"]);
            Assert.Equal("001234", template.RootElement.GetProperty("code").GetString());
            Assert.Single(template.RootElement.EnumerateObject());
            Assert.DoesNotContain("##code##", rawQuery);
            Assert.DoesNotContain("Your code", rawQuery);
            AssertSignature(request, rawQuery, "test-secret");
            return Json(200, "{\"Code\":\"OK\",\"BizId\":\"business-id\",\"RequestId\":\"request-id\"}");
        });
        using var client = new HttpClient(handler);
        var result = await provider.SendOtpAsync("sms", "https://dysmsapi.aliyuncs.com/",
            Delivery() with { PhoneNumber = phone }, credentials, env, client, 1500);
        Assert.Equal(Outcome.Continue, result.Outcome);
        Assert.Equal("business-id", result.ProviderMessageId);
        Assert.Equal(1, handler.Calls);
    }

    [Theory]
    [InlineData("ALIBABA_CLOUD_ACCESS_KEY_ID")]
    [InlineData("ALIBABA_CLOUD_ACCESS_KEY_SECRET")]
    public async Task MissingCredentialsFailThroughCredentialService(string setting)
    {
        var env = Settings();
        env[setting] = " ";
        var error = await Assert.ThrowsAsync<InvalidOperationException>(() =>
            new CredentialTokenService().GetCredentialsAsync(new AliyunProvider(env), new AppConfig()));
        Assert.Equal("provider credential unavailable", error.Message);
        Assert.Null(error.InnerException);
    }

    [Theory]
    [InlineData("+8613800138000", "13800138000", "86", null)]
    [InlineData("13800138000", "13800138000", null, "temporary-token")]
    [InlineData("+16501234567", "6501234567", "1", null)]
    [InlineData("+447911123456", "7911123456", "44", null)]
    [InlineData("+85291234567", "91234567", "852", null)]
    [InlineData("008613800138000", "13800138000", "86", null)]
    [InlineData("0085291234567", "91234567", "852", null)]
    [InlineData("  +12425551234  ", "2425551234", "1", null)]
    [InlineData("+390212345678", "0212345678", "39", null)]
    public async Task SendsExactEntraOtpInSignedVerificationRequest(
        string phone, string expectedPhone, string? countryCode, string? token)
    {
        var env = Settings();
        env["ALIBABA_CLOUD_SECURITY_TOKEN"] = token;
        var provider = new AliyunProvider(env);
        var credentials = await provider.FetchCredentialsAsync(new AppConfig());
        using var handler = new ResponseHandler(request =>
        {
            Assert.Equal(HttpMethod.Post, request.Method);
            Assert.Null(request.Content);
            Assert.Equal("SendSmsVerifyCode", Assert.Single(request.Headers.GetValues("x-acs-action")));
            Assert.Equal("2017-05-25", Assert.Single(request.Headers.GetValues("x-acs-version")));
            Assert.Equal("dypnsapi.aliyuncs.com", request.Headers.Host);
            Assert.Equal(token is not null, request.Headers.Contains("x-acs-security-token"));
            if (token is not null) Assert.Equal(token, Assert.Single(request.Headers.GetValues("x-acs-security-token")));

            var rawQuery = request.RequestUri!.OriginalString.Split('?')[1];
            var parameters = rawQuery.Split('&').Select(pair => pair.Split('=', 2))
                .ToDictionary(pair => Uri.UnescapeDataString(pair[0]), pair => Uri.UnescapeDataString(pair[1]));
            Assert.Equal(countryCode is null ? 7 : 8, parameters.Count);
            Assert.Equal(expectedPhone, parameters["PhoneNumber"]);
            if (countryCode is null) Assert.False(parameters.ContainsKey("CountryCode"));
            else Assert.Equal(countryCode, parameters["CountryCode"]);
            Assert.Equal("Test signature", parameters["SignName"]);
            Assert.Equal("SMS_TEST", parameters["TemplateCode"]);
            Assert.Equal("300", parameters["ValidTime"]);
            Assert.Equal("false", parameters["ReturnVerifyCode"]);
            Assert.Equal("0", parameters["AutoRetry"]);
            using var template = JsonDocument.Parse(parameters["TemplateParam"]);
            Assert.Equal("001234", template.RootElement.GetProperty("code").GetString());
            Assert.Equal("5", template.RootElement.GetProperty("min").GetString());
            Assert.Equal(2, template.RootElement.EnumerateObject().Count());
            Assert.DoesNotContain("##code##", parameters["TemplateParam"]);
            Assert.DoesNotContain("Your code", parameters["TemplateParam"]);
            AssertSignature(request, rawQuery, "test-secret");
            return Json(200, "{\"Code\":\"OK\",\"Success\":true,\"RequestId\":\"request-id\",\"Model\":{\"BizId\":\"business-id\"}}");
        });
        using var client = new HttpClient(handler);
        var result = await provider.SendOtpAsync("sms", "https://dypnsapi.aliyuncs.com/",
            Delivery() with { PhoneNumber = phone }, credentials, env, client, 1500);
        Assert.Equal(Outcome.Continue, result.Outcome);
        Assert.Equal("business-id", result.ProviderMessageId);
        Assert.Equal(1, handler.Calls);
    }

    [Fact]
    public async Task CredentialFetchHonorsCancellationAndReadsUpdatedSettings()
    {
        var env = Settings();
        var provider = new AliyunProvider(env);
        using var cancellation = new CancellationTokenSource();
        cancellation.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            provider.FetchCredentialsAsync(new AppConfig(), cancellation.Token));
        var original = await provider.FetchCredentialsAsync(new AppConfig());
        env["ALIBABA_CLOUD_ACCESS_KEY_SECRET"] = "new-secret";
        var updated = await provider.FetchCredentialsAsync(new AppConfig());
        Assert.Equal("test-secret", original.Secret);
        Assert.Equal("new-secret", updated.Secret);
    }

    [Theory]
    [InlineData("+15551234567", false, "15551234567", null)]
    [InlineData("+85291234567", false, "85291234567", null)]
    [InlineData("1380013800", false, "1380013800", null)]
    [InlineData("1380013800x", false, "1380013800x", null)]
    [InlineData("+15551234567", true, "5551234567", "1")]
    [InlineData("+85291234567", true, "91234567", "852")]
    [InlineData("1380013800", true, "1380013800", null)]
    [InlineData("1380013800x", true, "1380013800x", null)]
    [InlineData("+999123456", true, "+999123456", null)]
    [InlineData("+", true, "+", null)]
    [InlineData("8613800138000", true, "8613800138000", null)]
    [InlineData("+861x", true, "1x", "86")]
    public async Task PhoneValidationIsLeftToAliyunAndRejectionIsLogged(
        string phone, bool isVerification, string expectedPhone, string? countryCode)
    {
        var env = Settings();
        var logger = new CapturingLogger();
        using var handler = new ResponseHandler(request =>
        {
            var parameters = request.RequestUri!.OriginalString.Split('?')[1].Split('&')
                .Select(pair => pair.Split('=', 2))
                .ToDictionary(pair => Uri.UnescapeDataString(pair[0]), pair => Uri.UnescapeDataString(pair[1]));
            Assert.Equal(expectedPhone, parameters[isVerification ? "PhoneNumber" : "PhoneNumbers"]);
            if (countryCode is null) Assert.False(parameters.ContainsKey("CountryCode"));
            else Assert.Equal(countryCode, parameters["CountryCode"]);
            return Json(200, "{\"Code\":\"isv.MOBILE_NUMBER_ILLEGAL\",\"Success\":false}");
        });
        using var client = new HttpClient(handler);
        var endpoint = isVerification ? "https://dypnsapi.aliyuncs.com/" : "https://dysmsapi.aliyuncs.com/";
        var result = await new AliyunProvider(env).SendOtpAsync("sms", endpoint,
            Delivery() with { PhoneNumber = phone }, new ProviderCredentials("apiKey", "test-secret", "test-id"),
            env, client, 1500, logger);
        Assert.Equal(1, handler.Calls);
        Assert.Equal(Outcome.Fail, result.Outcome);
        Assert.Equal("provider_rejected", result.FailureReason);
        var state = Assert.Single(logger.ProcessedResponses);
        Assert.Equal("isv.MOBILE_NUMBER_ILLEGAL", state["ProviderStatus"]);
        Assert.Equal("provider_rejected", state["FailureReason"]);
        Assert.Equal(200, state["ProviderHttpStatus"]);
    }

    [Theory]
    [InlineData("voice", "https://dysmsapi.aliyuncs.com/", "001234", null)]
    [InlineData("sms", "https://dysmsapi.aliyuncs.com/", null, null)]
    [InlineData("sms", "https://dysmsapi.aliyuncs.com/", " ", null)]
    [InlineData("sms", "http://dysmsapi.aliyuncs.com/", "001234", null)]
    [InlineData("sms", "https://dysmsapi.aliyuncs.com/send", "001234", null)]
    [InlineData("sms", "https://dysmsapi.aliyuncs.com/?existing=1", "001234", null)]
    [InlineData("sms", "https://dysmsapi.aliyuncs.com/", "001234", "ALIYUN_SMS_SIGN_NAME")]
    [InlineData("sms", "https://dysmsapi.aliyuncs.com/", "001234", "ALIYUN_SMS_TEMPLATE_CODE")]
    [InlineData("sms", "https://dypnsapi.aliyuncs.com/", null, null)]
    [InlineData("sms", "https://dypnsapi.aliyuncs.com/", "001234", "ALIYUN_SMS_SIGN_NAME")]
    [InlineData("sms", "https://dypnsapi.aliyuncs.com/", "001234", "ALIYUN_SMS_TEMPLATE_CODE")]
    [InlineData("sms", "https://example.com/", "001234", null)]
    [InlineData("sms", "https://dypnsapi.aliyuncs.com.example.com/", "001234", null)]
    public async Task InvalidConfigurationNeverSends(string channel, string endpoint, string? otp, string? missing)
    {
        var env = Settings();
        if (missing is not null) env.Remove(missing);
        var provider = new AliyunProvider(env);
        using var handler = new ResponseHandler(_ => Json(200, "{\"Code\":\"OK\"}"));
        using var client = new HttpClient(handler);
        var error = await Assert.ThrowsAsync<PhoneProviderBase.ProviderSendException>(() =>
            provider.SendOtpAsync(channel, endpoint, Delivery() with { Otp = otp },
                new ProviderCredentials("apiKey", "test-secret", "test-id"), env, client, 1500));
        Assert.Equal(502, error.StatusCode);
        Assert.Equal(0, handler.Calls);
    }

    [Theory]
    [InlineData(200, "{\"Code\":\"OK\"}", Outcome.Continue, true, null)]
    [InlineData(200, "{\"Code\":\"isv.BUSINESS_LIMIT_CONTROL\"}", Outcome.Fail, true, "provider_rejected")]
    [InlineData(200, "{\"Code\":\"ok\"}", Outcome.Fail, true, "provider_rejected")]
    [InlineData(200, "{}", Outcome.Fail, false, "unrecognized_provider_status")]
    [InlineData(200, "null", Outcome.Fail, false, "unrecognized_provider_status")]
    [InlineData(429, "{\"Code\":\"OK\"}", Outcome.Fail, true, "provider_http_error")]
    [InlineData(500, "{\"Code\":\"InternalError\"}", Outcome.Fail, true, "provider_http_error")]
    [InlineData(200, "invalid-json", Outcome.Fail, false, "invalid_provider_json")]
    public async Task AcceptsOnlyHttpSuccessWithExactOkCode(
        int status, string body, Outcome outcome, bool recognized, string? reason)
    {
        var env = Settings();
        using var handler = new ResponseHandler(_ => Json(status, body));
        using var client = new HttpClient(handler);
        var result = await new AliyunProvider(env).SendOtpAsync("sms", "https://dysmsapi.aliyuncs.com/",
            Delivery(), new ProviderCredentials("apiKey", "test-secret", "test-id"), env, client, 1500);
        Assert.Equal(outcome, result.Outcome);
        Assert.Equal(recognized, result.StatusRecognized);
        Assert.Equal(reason, result.FailureReason);
        Assert.Equal(1, handler.Calls);
    }

    [Theory]
    [InlineData(200, "{\"Code\":\"OK\",\"Success\":true,\"RequestId\":\"request-id\"}", Outcome.Continue, true, null)]
    [InlineData(200, "{\"Code\":\"OK\",\"Success\":false}", Outcome.Fail, true, "provider_rejected")]
    [InlineData(200, "{\"Code\":\"OK\"}", Outcome.Fail, true, "provider_rejected")]
    [InlineData(200, "{\"Code\":\"isv.SMS_TEMPLATE_ILLEGAL\",\"Success\":true}", Outcome.Fail, true, "provider_rejected")]
    [InlineData(200, "{\"Code\":\"ok\",\"Success\":true}", Outcome.Fail, true, "provider_rejected")]
    [InlineData(200, "{}", Outcome.Fail, false, "unrecognized_provider_status")]
    [InlineData(200, "null", Outcome.Fail, false, "unrecognized_provider_status")]
    [InlineData(403, "{\"Code\":\"OK\",\"Success\":true}", Outcome.Fail, true, "provider_http_error")]
    [InlineData(200, "invalid-json", Outcome.Fail, false, "invalid_provider_json")]
    public async Task VerificationRequiresHttpSuccessExactOkAndSuccessFlag(
        int status, string body, Outcome outcome, bool recognized, string? reason)
    {
        var env = Settings();
        using var handler = new ResponseHandler(_ => Json(status, body));
        using var client = new HttpClient(handler);
        var result = await new AliyunProvider(env).SendOtpAsync("sms", "https://dypnsapi.aliyuncs.com/",
            Delivery(), new ProviderCredentials("apiKey", "test-secret", "test-id"), env, client, 1500);
        Assert.Equal(outcome, result.Outcome);
        Assert.Equal(recognized, result.StatusRecognized);
        Assert.Equal(reason, result.FailureReason);
        if (outcome == Outcome.Continue) Assert.Equal("request-id", result.ProviderMessageId);
        Assert.Equal(1, handler.Calls);
    }

    [Theory]
    [InlineData("https://dysmsapi.aliyuncs.com/")]
    [InlineData("https://dypnsapi.aliyuncs.com/")]
    public async Task TimeoutDoesNotRetry(string endpoint)
    {
        var env = Settings();
        using var handler = new TimeoutHandler();
        using var client = new HttpClient(handler);
        var error = await Assert.ThrowsAsync<PhoneProviderBase.ProviderSendException>(() =>
            new AliyunProvider(env).SendOtpAsync("sms", endpoint, Delivery(),
                new ProviderCredentials("apiKey", "test-secret", "test-id"), env, client, 25));
        Assert.Equal(504, error.StatusCode);
        Assert.Equal(1, handler.Calls);
    }

    [Fact]
    public void CanonicalQueryUsesRfc3986EncodingAndEncodedOrdinalSorting()
    {
        var parameters = new Dictionary<string, string>
        {
            ["z"] = "a b+!*'()~",
            ["a"] = "{\"code\":\"001234\"}",
        };
        Assert.Equal("a=%7B%22code%22%3A%22001234%22%7D&z=a%20b%2B%21%2A%27%28%29~",
            AliyunAcs3Signer.BuildCanonicalQuery(parameters));
    }

    private static void AssertSignature(HttpRequestMessage request, string rawQuery, string secret)
    {
        var authorization = request.Headers.Authorization!;
        Assert.Equal("ACS3-HMAC-SHA256", authorization.Scheme);
        var parts = authorization.Parameter!.Split(',').Select(part => part.Split('=', 2))
            .ToDictionary(part => part[0], part => part[1]);
        Assert.Equal("test-id", parts["Credential"]);
        var names = request.Headers.Where(header => header.Key.Equals("Host", StringComparison.OrdinalIgnoreCase)
                || header.Key.StartsWith("x-acs-", StringComparison.OrdinalIgnoreCase))
            .Select(header => header.Key.ToLowerInvariant()).OrderBy(name => name, StringComparer.Ordinal).ToArray();
        Assert.Equal(string.Join(';', names), parts["SignedHeaders"]);
        var headers = string.Concat(names.Select(name => name + ":" + string.Join(',', request.Headers.GetValues(name)) + "\n"));
        var emptyHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
        Assert.Equal(emptyHash, Assert.Single(request.Headers.GetValues("x-acs-content-sha256")));
        var canonical = "POST\n/\n" + rawQuery + "\n" + headers + "\n" + string.Join(';', names) + "\n" + emptyHash;
        var hash = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(canonical)));
        var expected = Convert.ToHexStringLower(HMACSHA256.HashData(Encoding.UTF8.GetBytes(secret),
            Encoding.UTF8.GetBytes("ACS3-HMAC-SHA256\n" + hash)));
        Assert.Equal(expected, parts["Signature"]);
    }

    private static HttpResponseMessage Json(int status, string body) =>
        new((HttpStatusCode)status) { Content = new StringContent(body, Encoding.UTF8, "application/json") };

    private sealed class ResponseHandler(Func<HttpRequestMessage, HttpResponseMessage> respond) : HttpMessageHandler
    {
        public int Calls { get; private set; }
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Calls++;
            return Task.FromResult(respond(request));
        }
    }

    private sealed class TimeoutHandler : HttpMessageHandler
    {
        public int Calls { get; private set; }
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Calls++;
            await Task.Delay(Timeout.InfiniteTimeSpan, cancellationToken);
            throw new InvalidOperationException("Timeout cancellation did not occur.");
        }
    }

    private sealed class CapturingLogger : ILogger
    {
        public List<Dictionary<string, object?>> ProcessedResponses { get; } = [];
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception,
            Func<TState, Exception?, string> formatter)
        {
            if (eventId.Name == "provider_response_processed"
                && state is IEnumerable<KeyValuePair<string, object?>> values)
                ProcessedResponses.Add(values.ToDictionary(pair => pair.Key, pair => pair.Value));
        }
    }
}
