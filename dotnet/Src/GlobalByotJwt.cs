using System.Net.Http.Headers;
using Microsoft.AspNetCore.Http;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Protocols;
using Microsoft.IdentityModel.Protocols.OpenIdConnect;
using Microsoft.IdentityModel.Tokens;

namespace Epp.Otp;

public sealed class GlobalByotJwt
{
    private const string MicrosoftPhoneProvider = "25ec60fa-f18d-41a4-b398-50044c90ce13";
    private readonly JsonWebTokenHandler _handler = new() { MapInboundClaims = false };
    private readonly TokenValidationParameters? _parameters;
    private readonly string? _tenant;
    private readonly bool _v2;

    public GlobalByotJwt(IEnv env) : this(env, null) { }

    internal GlobalByotJwt(IEnv env, BaseConfigurationManager? metadata)
    {
        if (AppConfig.ReadProviderName(env) != Providers.Aliyun21VProvider.ProviderName) return;
        if (!Guid.TryParseExact(env.Get("EPP_GLOBAL_TENANT_ID"), "D", out var tenant) || tenant == Guid.Empty)
            throw new InvalidOperationException("Invalid EPP_GLOBAL_TENANT_ID.");
        _tenant = tenant.ToString();
        _v2 = env.Get("EPP_GLOBAL_TOKEN_VERSION") switch
        {
            "1" => false,
            "2" => true,
            _ => throw new InvalidOperationException("Invalid EPP_GLOBAL_TOKEN_VERSION."),
        };
        var audience = env.Get("EPP_GLOBAL_AUDIENCE");
        if (_v2 ? !Guid.TryParseExact(audience, "D", out var id) || id == Guid.Empty
                : !Uri.TryCreate(audience, UriKind.Absolute, out var uri) || uri.Scheme is not ("api" or "https"))
            throw new InvalidOperationException("Invalid EPP_GLOBAL_AUDIENCE.");

        var authority = $"https://login.microsoftonline.com/{_tenant}" + (_v2 ? "/v2.0" : "");
        _parameters = new TokenValidationParameters
        {
            ConfigurationManager = metadata ?? new ConfigurationManager<OpenIdConnectConfiguration>(
                $"{authority}/.well-known/openid-configuration", new OpenIdConnectConfigurationRetriever()),
            ValidIssuer = _v2 ? authority : $"https://sts.windows.net/{_tenant}/",
            ValidAudience = audience,
            IgnoreTrailingSlashWhenValidatingAudience = false,
            ValidAlgorithms = [SecurityAlgorithms.RsaSha256],
            ValidateIssuerSigningKey = true,
            ValidateIssuer = true,
            ValidateAudience = true,
            ValidateLifetime = true,
            RequireExpirationTime = true,
            RequireSignedTokens = true,
            ClockSkew = TimeSpan.FromSeconds(30),
        };
    }

    internal async Task<int> AuthenticateAsync(HttpRequest request, string? payloadTenant)
    {
        var headers = request.Headers.Authorization;
        if (_parameters is null || headers.Count != 1 || !AuthenticationHeaderValue.TryParse(headers[0], out var auth)
            || !auth.Scheme.Equals("Bearer", StringComparison.OrdinalIgnoreCase) || string.IsNullOrEmpty(auth.Parameter))
            return StatusCodes.Status401Unauthorized;

        var result = await _handler.ValidateTokenAsync(auth.Parameter, _parameters);
        if (!result.IsValid || result.SecurityToken is not JsonWebToken token
            || token.Issuer != _parameters.ValidIssuer || !token.Audiences.SequenceEqual([_parameters.ValidAudience!]))
            return StatusCodes.Status401Unauthorized;

        var identity = result.ClaimsIdentity;
        if (identity.FindFirst("tid")?.Value != _tenant || identity.FindFirst("ver")?.Value != (_v2 ? "2.0" : "1.0")
            || identity.FindFirst(_v2 ? "azp" : "appid")?.Value != MicrosoftPhoneProvider
            || identity.HasClaim(c => c.Type == "scp") || !identity.HasClaim("roles", "Epp.Invoke")
            || (payloadTenant is not null && !string.Equals(payloadTenant, _tenant, StringComparison.OrdinalIgnoreCase)))
            return StatusCodes.Status403Forbidden;
        return StatusCodes.Status200OK;
    }
}
