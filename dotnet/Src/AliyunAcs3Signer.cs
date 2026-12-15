using System.Globalization;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;

namespace Epp.Otp;

internal static class AliyunAcs3Signer
{
    internal static string BuildCanonicalQuery(IEnumerable<KeyValuePair<string, string>> parameters) =>
        string.Join("&", parameters
            .Select(parameter => new KeyValuePair<string, string>(
                Uri.EscapeDataString(parameter.Key), Uri.EscapeDataString(parameter.Value)))
            .OrderBy(parameter => parameter.Key, StringComparer.Ordinal)
            .ThenBy(parameter => parameter.Value, StringComparer.Ordinal)
            .Select(parameter => parameter.Key + "=" + parameter.Value));

    internal static void Sign(
        HttpRequestMessage request, string canonicalQuery, string accessKeyId, string accessKeySecret,
        string? securityToken, DateTime utcNow, string nonce)
    {
        var uri = request.RequestUri ?? throw new InvalidOperationException("Aliyun endpoint is required.");
        var payloadHash = Hash(string.Empty);
        request.Headers.Host = uri.Authority;
        request.Headers.Add("x-acs-content-sha256", payloadHash);
        request.Headers.Add("x-acs-date", utcNow.ToUniversalTime().ToString(
            "yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture));
        request.Headers.Add("x-acs-signature-nonce", nonce);
        if (!string.IsNullOrWhiteSpace(securityToken))
            request.Headers.Add("x-acs-security-token", securityToken);

        var headers = new SortedDictionary<string, string>(StringComparer.Ordinal);
        foreach (var header in request.Headers)
        {
            var name = header.Key.ToLowerInvariant();
            if (name == "host" || name.StartsWith("x-acs-", StringComparison.Ordinal))
                headers.Add(name, string.Join(",", header.Value).Trim());
        }

        var signedHeaders = string.Join(";", headers.Keys);
        var canonicalHeaders = string.Concat(headers.Select(header => header.Key + ":" + header.Value + "\n"));
        // Sign the original RFC 3986 query, not the URI's potentially normalized representation.
        var canonicalRequest = request.Method.Method + "\n/\n" + canonicalQuery + "\n"
            + canonicalHeaders + "\n" + signedHeaders + "\n" + payloadHash;
        var signature = Convert.ToHexStringLower(HMACSHA256.HashData(
            Encoding.UTF8.GetBytes(accessKeySecret),
            Encoding.UTF8.GetBytes("ACS3-HMAC-SHA256\n" + Hash(canonicalRequest))));
        request.Headers.Authorization = new AuthenticationHeaderValue("ACS3-HMAC-SHA256",
            "Credential=" + accessKeyId + ",SignedHeaders=" + signedHeaders + ",Signature=" + signature);
    }

    private static string Hash(string value) =>
        Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
}
