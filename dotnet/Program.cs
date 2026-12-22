using Epp.Otp;
using Epp.Otp.Providers;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Azure.Functions.Worker.Builder;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

var builder = FunctionsApplication.CreateBuilder(args);

builder.ConfigureFunctionsWebApplication();

// Application events use selected metadata; provider URLs must not appear in factory logs.
builder.Logging.AddFilter("System.Net.Http.HttpClient." + SendOtp.ProviderHttpClientName, LogLevel.None);
builder.Services.AddHttpClient(SendOtp.ProviderHttpClientName)
	.ConfigurePrimaryHttpMessageHandler(() => new HttpClientHandler { AllowAutoRedirect = false });
builder.Services.AddSingleton<IEnv, ProcessEnv>();
builder.Services.AddSingleton<ISecretResolver, SecretResolver>();
builder.Services.AddSingleton<JweDecryptor>();
#if ALIYUN_CHINA
if (AppConfig.ReadProviderName(new ProcessEnv()) != Aliyun21VProvider.ProviderName)
    throw new InvalidOperationException("The China package requires EPP_PROVIDER_NAME=aliyun-21v.");
#else
builder.Services.AddSingleton<PhoneProviderBase, AliyunProvider>();
builder.Services.AddSingleton<PhoneProviderBase, AliyunRelayProvider>();
#endif
builder.Services.AddSingleton<PhoneProviderBase, Aliyun21VProvider>();
builder.Services.AddSingleton<GlobalByotJwt>();

builder.Services.AddSingleton<CredentialTokenService>();
builder.Services.AddSingleton<SendOtp>();

await builder.Build().RunAsync();
