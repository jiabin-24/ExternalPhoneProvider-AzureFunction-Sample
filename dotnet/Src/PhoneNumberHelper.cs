using System.Globalization;
using PhoneNumbers;

namespace Epp.Otp;

internal static class PhoneNumberHelper
{
    private static readonly PhoneNumberUtil PhoneUtil = PhoneNumberUtil.GetInstance();
    private static readonly HashSet<string> CallingCodes = PhoneUtil.GetSupportedCallingCodes()
        .Select(code => code.ToString(CultureInfo.InvariantCulture))
        .ToHashSet(StringComparer.Ordinal);

    // 用于白名单匹配：解析国际号码并提取本地号码，不限定国家；无国际前缀或解析失败时不匹配。
    public static string? GetNationalNumber(string phone)
    {
        var prefixLength = InternationalPrefixLength(phone);
        if (prefixLength == 0) return null;
        try
        {
            var parsed = PhoneUtil.Parse("+" + phone[prefixLength..], null);
            return PhoneUtil.GetNationalSignificantNumber(parsed);
        }
        catch (NumberParseException)
        {
            return null;
        }
    }

    // 短信服务保留国家区号；号码认证服务将国家区号与本地号码分开传递。
    public static (string PhoneNumber, string? CountryCode) NormalizeForDelivery(
        string phone, bool separateCountryCode)
    {
        phone = phone.Trim();
        var prefixLength = InternationalPrefixLength(phone);
        if (prefixLength == 0) return (phone, null);

        var internationalNumber = phone[prefixLength..];
        if (!separateCountryCode) return (internationalNumber, null);

        // 发送格式转换只切分国家区号，不做号码解析，保留原始数字及本地号码的前导零。
        for (var length = 1; length <= 3 && length < internationalNumber.Length; length++)
        {
            var countryCode = internationalNumber[..length];
            if (CallingCodes.Contains(countryCode))
                return (internationalNumber[length..], countryCode);
        }
        // 无法识别国家区号时保留原号码，沿用原有供应商处理行为。
        return (phone, null);
    }

    // 同时支持 + 和 00 国际前缀；无前缀时不猜测国家区号。
    private static int InternationalPrefixLength(string phone) => phone.StartsWith('+') ? 1
        : phone.StartsWith("00", StringComparison.Ordinal) ? 2 : 0;
}
