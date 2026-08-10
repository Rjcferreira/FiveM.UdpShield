using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Net.NetworkInformation;
using System.Diagnostics;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.SignalR;

RuntimeDiagnostics.Install();
var initialConfig = ConfigStore.Load();
ServerConfigWriter.Write(initialConfig);
var panelIntegrity = PanelIntegrity.Validate();
var builder = WebApplication.CreateBuilder(args);
builder.WebHost.UseUrls($"http://{initialConfig.PanelBindAddress}:{initialConfig.PanelPort}");
builder.WebHost.UseWebRoot(Path.Combine(AppContext.BaseDirectory, "wwwroot"));
builder.Logging.AddProvider(new PersistentFileLoggerProvider());
builder.Services.AddSignalR();
var readyOnThisMachine = panelIntegrity.Valid && initialConfig.ProtectionEnabled && initialConfig.ConfigurationConfirmed && string.Equals(initialConfig.ConfiguredForMachine, Environment.MachineName, StringComparison.OrdinalIgnoreCase);
builder.Services.AddSingleton(panelIntegrity);
builder.Services.AddSingleton(new ShieldState(readyOnThisMachine, initialConfig.ConfigurationConfirmed && string.Equals(initialConfig.ConfiguredForMachine, Environment.MachineName, StringComparison.OrdinalIgnoreCase), panelIntegrity));
builder.Services.AddSingleton(new ConfigStore(initialConfig));
builder.Services.AddHostedService<UdpShieldWorker>();
builder.Services.AddHostedService<TcpShieldWorker>();
var app = builder.Build();
app.Use(async (context, next) => {
    var started = Stopwatch.GetTimestamp();
    try {
        await next();
        if (context.Request.Path.StartsWithSegments("/api") || context.Response.StatusCode >= 400)
            RuntimeDiagnostics.Event("INFO", "HTTP", $"{context.Request.Method} {context.Request.Path} -> {context.Response.StatusCode} remote={context.Connection.RemoteIpAddress} elapsedMs={Stopwatch.GetElapsedTime(started).TotalMilliseconds:F1}");
    } catch (Exception ex) {
        RuntimeDiagnostics.Event("ERROR", "HTTP", $"{context.Request.Method} {context.Request.Path} failed remote={context.Connection.RemoteIpAddress}", ex);
        throw;
    }
});
app.Use(async (context, next) => {
    if (!MachineNetwork.IsRequestFromThisMachine(context.Connection.RemoteIpAddress, context.Connection.LocalIpAddress)) {
        context.Response.StatusCode = StatusCodes.Status403Forbidden;
        await context.Response.WriteAsJsonAsync(new { error = "Painel administrativo disponível apenas na própria máquina onde o Shield está instalado." });
        return;
    }
    await next();
});
app.Use(async (context, next) => {
    var protectedRequest = context.Request.Path.StartsWithSegments("/hubs") ||
        (context.Request.Path.StartsWithSegments("/api") && context.Request.Path != "/api/status" && context.Request.Path != "/api/integrity");
    if (!panelIntegrity.Valid && protectedRequest) {
        context.Response.StatusCode = StatusCodes.Status423Locked;
        await context.Response.WriteAsJsonAsync(new { error = "Integridade do painel violada. Restaura os ficheiros oficiais e reinicia a aplicação.", integrityValid = false });
        return;
    }
    await next();
});
app.UseDefaultFiles(); app.UseStaticFiles();
app.MapGet("/defense-map.png", () => { var embedded = Assembly.GetExecutingAssembly().GetManifestResourceStream("FiveMUdpShield.DefenseMap.png"); if (embedded is not null) return Results.Stream(embedded, "image/png", enableRangeProcessing: true); var file = Path.Combine(AppContext.BaseDirectory, "wwwroot", "defense-map.png"); return File.Exists(file) ? Results.File(file, "image/png") : Results.NotFound(); });
app.MapHub<LogHub>("/hubs/logs");
app.MapGet("/api/status", (ShieldState s) => Results.Ok(s.Snapshot()));
app.MapGet("/api/integrity", (PanelIntegrityReport integrity) => Results.Ok(integrity));
app.MapGet("/api/blacklist", (ShieldState s) => Results.Ok(s.Bans.Values.OrderByDescending(x => x.ExpiresAt)));
app.MapGet("/api/history", (ShieldState s) => Results.Ok(s.History.ToArray()));
app.MapGet("/api/runtime-log", () => Results.Text(RuntimeDiagnostics.ReadTail(2000), "text/plain; charset=utf-8"));
app.MapGet("/api/config", (ConfigStore c) => Results.Ok(c.Current));
app.MapGet("/api/discovery", async (HttpContext context, ConfigStore store) => { context.Response.Headers.CacheControl = "no-store, no-cache, must-revalidate"; context.Response.Headers.Pragma = "no-cache"; return Results.Ok(await NetworkDiscovery.DetectAsync(store.Current)); });
app.MapGet("/api/environment", () => Results.Ok(new {
    installDirectory = AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar),
    configFile = Path.Combine(AppContext.BaseDirectory, "config.json"),
    executable = Environment.ProcessPath,
    serverConfigSnippetFile = ServerConfigWriter.Path,
    machineName = Environment.MachineName,
    os = Environment.OSVersion.VersionString,
    isAdministrator = OperatingSystem.IsWindows() && new System.Security.Principal.WindowsPrincipal(System.Security.Principal.WindowsIdentity.GetCurrent()).IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator)
}));
app.MapGet("/api/server-config", (ConfigStore c) => Results.Text(ServerConfigWriter.Build(c.Current), "text/plain; charset=utf-8"));
app.MapPut("/api/config", async (ShieldConfig input, ConfigStore c, ShieldState s) => {
    if (!IPAddress.TryParse(input.PublicBindAddress, out _) || !IPAddress.TryParse(input.GameAddress, out _) || !IPAddress.TryParse(input.PanelBindAddress, out _) || input.PublicPort is < 1 or > 65535 || input.GamePort is < 1 or > 65535 || input.PublicPort == input.GamePort || input.PanelPort is < 1 or > 65535 || input.PacketsPerSecond < 10 || input.BurstPacketsPerSecond < input.PacketsPerSecond || input.AnomalySeconds is < 1 or > 10 || input.BanSeconds < 1 || input.MaxPacketBytes is < 64 or > 65507 || input.SessionIdleSeconds is < 5 or > 3600 || input.HistoryLimit is < 10 or > 10000) return Results.BadRequest("Valores inválidos: confirma os IPs e utiliza portas pública e interna diferentes.");
    var normalized = BindAddressHelper.Normalize(input) with { ProtectionEnabled = c.Current.ProtectionEnabled, ConfigurationConfirmed = true, ConfiguredForMachine = Environment.MachineName }; await c.SaveAsync(normalized); FirewallRules.Apply(normalized); s.HistoryLimit = normalized.HistoryLimit; s.IsConfigured = true; s.StartupError = null; s.AddHistory($"Configuração confirmada nesta máquina ({Environment.MachineName}); reinício necessário"); return Results.Ok(new { config = normalized, restartRequired = true, bindAddressAdjusted = normalized.PublicBindAddress != input.PublicBindAddress || normalized.GameAddress != input.GameAddress || normalized.PanelBindAddress != input.PanelBindAddress });
});
app.MapPost("/api/activation/{enabled:bool}", async (bool enabled, ConfigStore c, ShieldState s) => {
    var current = c.Current;
    if (enabled && (!current.ConfigurationConfirmed || !string.Equals(current.ConfiguredForMachine, Environment.MachineName, StringComparison.OrdinalIgnoreCase))) return Results.BadRequest("A configuração ainda não foi confirmada nesta máquina. Abre Configuração, revê os valores e carrega em Guardar.");
    if (enabled && (!IPAddress.TryParse(current.PublicBindAddress, out _) || !IPAddress.TryParse(current.GameAddress, out _) || current.PublicPort == current.GamePort || current.PublicPort is < 1 or > 65535 || current.GamePort is < 1 or > 65535)) return Results.BadRequest("Configuração incompleta: confirma IPs e usa portas pública e interna diferentes.");
    if (enabled) {
        var failure = ActivationPreflight.Validate(current);
        if (failure is not null) { s.StartupError = failure; s.AddHistory($"Ativação recusada: {failure}", "danger"); return Results.BadRequest(failure); }
    }
    var updated = current with { ProtectionEnabled = enabled };
    await c.SaveAsync(updated); FirewallRules.Apply(updated); s.IsActivated = enabled; s.StartupError = null;
    s.AddHistory(enabled ? "Proteção ativada; reinício necessário para iniciar o proxy UDP" : "Proteção desativada; reinício necessário", enabled ? "info" : "danger");
    return Results.Ok(new { activated = enabled, restartRequired = true });
});
app.MapDelete("/api/blacklist/{ip}", (string ip, ShieldState s) => { s.Unban(ip); return Results.NoContent(); });
app.MapPost("/api/restart", (IHostApplicationLifetime lifetime, ShieldState s) => {
    var exe = Environment.ProcessPath!; var workDir = AppContext.BaseDirectory; s.AddHistory("Reinício completo solicitado pelo painel");
    var psExe = exe.Replace("'", "''"); var psWorkDir = workDir.Replace("'", "''");
    Process.Start(new ProcessStartInfo("powershell.exe", $"-NoProfile -WindowStyle Hidden -Command \"Start-Sleep -Seconds 2; Start-Process -FilePath '{psExe}' -WorkingDirectory '{psWorkDir}' -WindowStyle Hidden\"") { UseShellExecute = true, WindowStyle = ProcessWindowStyle.Hidden, WorkingDirectory = workDir });
    _ = Task.Run(async () => { await Task.Delay(350); lifetime.StopApplication(); }); return Results.Accepted(value: new { action = "restart", graceful = true });
});
app.MapPost("/api/shutdown", (IHostApplicationLifetime lifetime, ShieldState s) => { s.AddHistory("Encerramento completo solicitado pelo painel", "danger"); _ = Task.Run(async () => { await Task.Delay(350); lifetime.StopApplication(); }); return Results.Accepted(value: new { action = "shutdown", graceful = true }); });
app.Lifetime.ApplicationStarted.Register(() => RuntimeDiagnostics.Started(initialConfig));
try { app.Run(); }
catch (Exception ex) { RuntimeDiagnostics.Failed(ex); throw; }

public static class RuntimeDiagnostics {
    private static readonly object Gate = new();
    private static string ErrorFile => Path.Combine(AppContext.BaseDirectory, "startup-error.log");
    private static string StatusFile => Path.Combine(AppContext.BaseDirectory, "startup-status.log");
    public static string LogDirectory => Path.Combine(AppContext.BaseDirectory, "logs");
    public static void Install() {
        AppDomain.CurrentDomain.UnhandledException += (_, eventArgs) => { if (eventArgs.ExceptionObject is Exception ex) Failed(ex); };
        TaskScheduler.UnobservedTaskException += (_, eventArgs) => { Failed(eventArgs.Exception); eventArgs.SetObserved(); };
        try { if (Directory.Exists(LogDirectory)) foreach (var file in Directory.GetFiles(LogDirectory, "*.log").Where(x => File.GetLastWriteTimeUtc(x) < DateTime.UtcNow.AddDays(-30))) File.Delete(file); } catch { }
    }
    public static void Started(ShieldConfig config) {
        try { if (File.Exists(ErrorFile)) File.Delete(ErrorFile); File.WriteAllText(StatusFile, $"{DateTimeOffset.Now:O} STARTED machine={Environment.MachineName} panel=http://{config.PanelBindAddress}:{config.PanelPort} public-tcp-udp={config.PublicBindAddress}:{config.PublicPort} upstream-tcp-udp={config.GameAddress}:{config.GamePort}{Environment.NewLine}"); } catch { }
        Event("INFO", "STARTUP", $"Aplicacao iniciada; machine={Environment.MachineName}; panel={config.PanelBindAddress}:{config.PanelPort}; public-tcp-udp={config.PublicBindAddress}:{config.PublicPort}; upstream-tcp-udp={config.GameAddress}:{config.GamePort}; activated={config.ProtectionEnabled}; confirmed={config.ConfigurationConfirmed}");
    }
    public static void Failed(Exception exception) {
        try { File.WriteAllText(ErrorFile, $"{DateTimeOffset.Now:O} machine={Environment.MachineName}{Environment.NewLine}{exception}{Environment.NewLine}"); } catch { }
        Event("CRITICAL", "UNHANDLED", exception.Message, exception);
    }
    public static void Event(string level, string category, string message, Exception? exception = null) {
        try {
            lock (Gate) {
                Directory.CreateDirectory(LogDirectory);
                var line = $"{DateTimeOffset.Now:O} [{level}] [{category}] pid={Environment.ProcessId} {message}";
                if (exception is not null) line += $"{Environment.NewLine}{exception}";
                File.AppendAllText(Path.Combine(LogDirectory, $"shield-{DateTime.Now:yyyy-MM-dd}.log"), line + Environment.NewLine, new UTF8Encoding(false));
            }
        } catch { }
    }
    public static string ReadTail(int maximumLines) {
        try {
            var latest = Directory.Exists(LogDirectory) ? Directory.GetFiles(LogDirectory, "shield-*.log").OrderByDescending(File.GetLastWriteTimeUtc).FirstOrDefault() : null;
            if (latest is null) return "Ainda nao existem logs de runtime.";
            return string.Join(Environment.NewLine, File.ReadLines(latest).TakeLast(Math.Clamp(maximumLines, 10, 10000)));
        } catch (Exception ex) { return $"Falha ao ler logs: {ex.Message}"; }
    }
}

public sealed class PersistentFileLoggerProvider : ILoggerProvider {
    public ILogger CreateLogger(string categoryName) => new PersistentFileLogger(categoryName);
    public void Dispose() { }
}
public sealed class PersistentFileLogger(string category) : ILogger {
    public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
    public bool IsEnabled(LogLevel logLevel) => logLevel >= LogLevel.Information;
    public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter) {
        if (IsEnabled(logLevel)) RuntimeDiagnostics.Event(logLevel.ToString().ToUpperInvariant(), category, formatter(state, exception), exception);
    }
}

public sealed record PanelIntegrityReport(bool Valid, string Message);
public static class PanelIntegrity {
    private const string CommunityHash = "CC0F6579089A5040B9DE5779B6EA8FC4B9AA554BFEF6E2EB17C6A34D01BA6792";
    private const string LegalHash = "49AFD19F169B4D68553035DC19DE2778E48C8EA82579F8825F4B9B91FC7AC8DC";
    public static PanelIntegrityReport Validate() {
        try {
            var file = Path.Combine(AppContext.BaseDirectory, "wwwroot", "index.html");
            if (!File.Exists(file)) return new(false, "Ficheiro principal do painel em falta.");
            var html = File.ReadAllText(file, Encoding.UTF8);
            var community = Regex.Match(html, "<div class=\"community-links\">.*?</div>", RegexOptions.Singleline).Value;
            var legal = Regex.Match(html, "<div id=\"legalModal\".*?</footer></div></div>", RegexOptions.Singleline).Value;
            if (string.IsNullOrEmpty(community) || string.IsNullOrEmpty(legal)) return new(false, "Conteúdo protegido removido.");
            if (!FixedEquals(Hash(community), CommunityHash) || !FixedEquals(Hash(legal), LegalHash)) return new(false, "Termos, PayPal ou Discord foram alterados.");
            return new(true, "Conteúdo protegido verificado.");
        } catch (Exception ex) { return new(false, $"Não foi possível validar a integridade: {ex.GetType().Name}."); }
    }
    private static string Hash(string value) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
    private static bool FixedEquals(string left, string right) => CryptographicOperations.FixedTimeEquals(Encoding.ASCII.GetBytes(left), Encoding.ASCII.GetBytes(right));
}

public sealed record ShieldConfig(string PublicBindAddress = "", int PublicPort = 30120, string GameAddress = "", int GamePort = 30121, string PanelBindAddress = "", int PanelPort = 8080, int PacketsPerSecond = 120, int BurstPacketsPerSecond = 250, int AnomalySeconds = 2, int BanSeconds = 300, int MaxPacketBytes = 8192, int SessionIdleSeconds = 30, int HistoryLimit = 500, bool ProtectionEnabled = false, bool ConfigurationConfirmed = false, string ConfiguredForMachine = "");
public sealed record BanEntry(string Ip, string Reason, DateTimeOffset ExpiresAt);
public sealed record SecurityEvent(DateTimeOffset At, string Level, string Message);
public sealed class ConfigStore {
    private static readonly string path = Path.Combine(AppContext.BaseDirectory, "config.json"); public ShieldConfig Current { get; private set; }
    public ConfigStore(ShieldConfig initial) => Current = initial;
    public static ShieldConfig Load() { try { if (File.Exists(path)) { var loaded = JsonSerializer.Deserialize<ShieldConfig>(File.ReadAllText(path)) ?? new(); var normalized = BindAddressHelper.Normalize(loaded, !string.IsNullOrWhiteSpace(loaded.ConfiguredForMachine) && !string.Equals(loaded.ConfiguredForMachine, Environment.MachineName, StringComparison.OrdinalIgnoreCase)); if (normalized != loaded) File.WriteAllText(path, JsonSerializer.Serialize(normalized, new JsonSerializerOptions { WriteIndented = true })); return normalized; } } catch (Exception ex) { RuntimeDiagnostics.Failed(ex); } var detected = NetworkDiscovery.CreateSuggestedConfig(); try { File.WriteAllText(path, JsonSerializer.Serialize(detected, new JsonSerializerOptions { WriteIndented = true })); } catch { } return detected; }
    public async Task SaveAsync(ShieldConfig c) { Current = c; await File.WriteAllTextAsync(path, JsonSerializer.Serialize(c, new JsonSerializerOptions { WriteIndented = true })); ServerConfigWriter.Write(c); RuntimeDiagnostics.Event("INFO", "CONFIG", $"Configuracao guardada; public={c.PublicBindAddress}:{c.PublicPort}; upstream={c.GameAddress}:{c.GamePort}; panel={c.PanelBindAddress}:{c.PanelPort}; enabled={c.ProtectionEnabled}; confirmed={c.ConfigurationConfirmed}"); }
}
public static class ServerConfigWriter {
    public static string Path => System.IO.Path.Combine(AppContext.BaseDirectory, "FiveM-UDP-Shield-endpoints.cfg");
    public static string Build(ShieldConfig config) => $"# Gerado automaticamente na maquina {Environment.MachineName}{Environment.NewLine}# FiveM escuta internamente em TCP e UDP na mesma porta; o Shield recebe ambos na porta publica.{Environment.NewLine}endpoint_add_tcp \"{config.GameAddress}:{config.GamePort}\"{Environment.NewLine}endpoint_add_udp \"{config.GameAddress}:{config.GamePort}\"{Environment.NewLine}sv_endpointprivacy true{Environment.NewLine}";
    public static void Write(ShieldConfig config) { try { File.WriteAllText(Path, Build(config), new UTF8Encoding(false)); RuntimeDiagnostics.Event("INFO", "SERVERCFG", $"Snippet gerado com TCP e UDP em {config.GameAddress}:{config.GamePort}"); } catch (Exception ex) { RuntimeDiagnostics.Event("ERROR", "SERVERCFG", "Falha ao escrever o snippet do FiveM", ex); } }
}
public static class BindAddressHelper {
    public static ShieldConfig Normalize(ShieldConfig config, bool forceMachineAddresses = false) {
        var detected = MachineNetwork.GetRequiredPrimaryIpv4();
        var oldAddressesMatch = string.Equals(config.GameAddress, config.PublicBindAddress, StringComparison.OrdinalIgnoreCase) || string.Equals(config.GameAddress, config.PanelBindAddress, StringComparison.OrdinalIgnoreCase);
        var publicBind = !forceMachineAddresses && IsBindable(config.PublicBindAddress, allowAny: false) ? config.PublicBindAddress : detected;
        var panelBind = !forceMachineAddresses && IsBindable(config.PanelBindAddress, allowAny: false) ? config.PanelBindAddress : detected;
        var gameAddress = !forceMachineAddresses && !oldAddressesMatch && IPAddress.TryParse(config.GameAddress, out var game) && game.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(game) && !game.Equals(IPAddress.Any) ? config.GameAddress : detected;
        return config with { PublicBindAddress = publicBind, GameAddress = gameAddress, PanelBindAddress = panelBind };
    }
    public static bool IsBindable(string value, bool allowAny) {
        if (!IPAddress.TryParse(value, out var address) || address.AddressFamily != AddressFamily.InterNetwork) return false;
        if (IPAddress.IsLoopback(address)) return false;
        if (allowAny && address.Equals(IPAddress.Any)) return true;
        return NetworkInterface.GetAllNetworkInterfaces().SelectMany(x => x.GetIPProperties().UnicastAddresses).Any(x => x.Address.Equals(address));
    }
}
public static class MachineNetwork {
    public static string GetRequiredPrimaryIpv4() => TryGetPrimaryIpv4() ?? throw new InvalidOperationException("Nenhuma interface IPv4 ativa foi encontrada nesta máquina.");
    public static string? TryGetPrimaryIpv4() {
        try { using var socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp); socket.Connect("1.1.1.1", 53); if (socket.LocalEndPoint is IPEndPoint endpoint && IsUsable(endpoint.Address)) return endpoint.Address.ToString(); } catch { }
        try { return NetworkInterface.GetAllNetworkInterfaces().Where(x => x.OperationalStatus == OperationalStatus.Up && x.NetworkInterfaceType != NetworkInterfaceType.Loopback).OrderByDescending(x => x.GetIPProperties().GatewayAddresses.Any(g => g.Address.AddressFamily == AddressFamily.InterNetwork)).SelectMany(x => x.GetIPProperties().UnicastAddresses).Select(x => x.Address).FirstOrDefault(IsUsable)?.ToString(); } catch { return null; }
    }
    public static bool IsAssigned(IPAddress address) => NetworkInterface.GetAllNetworkInterfaces().SelectMany(x => x.GetIPProperties().UnicastAddresses).Any(x => x.Address.Equals(address));
    public static bool IsRequestFromThisMachine(IPAddress? remote, IPAddress? local) => remote is null || IPAddress.IsLoopback(remote) || (local is not null && remote.Equals(local)) || IsAssigned(remote);
    private static bool IsUsable(IPAddress address) => address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(address) && !address.Equals(IPAddress.Any) && !address.Equals(IPAddress.Broadcast);
}
public static class ActivationPreflight {
    public static string? Validate(ShieldConfig config) {
        if (!BindAddressHelper.IsBindable(config.PublicBindAddress, allowAny: false)) return "O IP de escuta UDP não pertence às interfaces ativas desta máquina. Executa novamente a deteção automática.";
        if (!BindAddressHelper.IsBindable(config.PanelBindAddress, allowAny: false)) return "O IP do painel não pertence às interfaces ativas desta máquina. Executa novamente a deteção automática.";
        try {
            var occupied = IPGlobalProperties.GetIPGlobalProperties().GetActiveUdpListeners().Any(x => x.Port == config.PublicPort && (x.Address.Equals(IPAddress.Any) || x.Address.ToString() == config.PublicBindAddress));
            var tcpOccupied = IPGlobalProperties.GetIPGlobalProperties().GetActiveTcpListeners().Any(x => x.Port == config.PublicPort && (x.Address.Equals(IPAddress.Any) || x.Address.ToString() == config.PublicBindAddress));
            if (tcpOccupied) return $"A porta TCP publica {config.PublicPort} ja esta ocupada. O FiveM deve usar TCP e UDP na porta interna {config.GamePort}; deixa a porta publica exclusivamente para o Shield.";
            if (occupied) return $"A porta UDP pública {config.PublicPort} já está ocupada. Normalmente é o FXServer: move o FiveM para a porta interna {config.GamePort} e deixa {config.PublicPort} exclusivamente para o Shield.";
        } catch (Exception ex) { return $"O Windows não permitiu verificar a porta UDP: {ex.Message}"; }
        return null;
    }
}
public static class FirewallRules {
    public static void Apply(ShieldConfig c) { Run("advfirewall firewall delete rule name=\"FiveM UDP Shield - UDP\""); Run("advfirewall firewall delete rule name=\"FiveM UDP Shield - TCP\""); Run($"advfirewall firewall add rule name=\"FiveM UDP Shield - UDP\" dir=in action=allow protocol=UDP localip={c.PublicBindAddress} localport={c.PublicPort} profile=any"); Run($"advfirewall firewall add rule name=\"FiveM UDP Shield - TCP\" dir=in action=allow protocol=TCP localip={c.PublicBindAddress} localport={c.PublicPort} profile=any"); Run("advfirewall firewall delete rule name=\"FiveM UDP Shield - Panel\""); }
    private static void Run(string args) { try { using var p = Process.Start(new ProcessStartInfo("netsh", args) { CreateNoWindow = true, UseShellExecute = false }); p?.WaitForExit(5000); RuntimeDiagnostics.Event(p?.ExitCode == 0 ? "INFO" : "WARN", "FIREWALL", $"netsh {args}; exitCode={p?.ExitCode}"); } catch (Exception ex) { RuntimeDiagnostics.Event("ERROR", "FIREWALL", $"netsh {args}", ex); } }
}
public sealed record DetectedEndpoint(string Address, int Port, string Process);
public sealed record DetectedConfigEndpoint(string Address, int Port, string File);
public static class NetworkDiscovery {
    public static async Task<object> DetectAsync(ShieldConfig? current = null) {
        var localIps = NetworkInterface.GetAllNetworkInterfaces().Where(n => n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType != NetworkInterfaceType.Loopback).SelectMany(n => n.GetIPProperties().UnicastAddresses).Where(a => a.Address.AddressFamily == AddressFamily.InterNetwork).Select(a => a.Address.ToString()).Distinct().ToArray();
        var udpListeners = IPGlobalProperties.GetIPGlobalProperties().GetActiveUdpListeners().Select(x => new { address = x.Address.ToString(), port = x.Port }).OrderBy(x => x.port).ToArray();
        var tcpListeners = IPGlobalProperties.GetIPGlobalProperties().GetActiveTcpListeners().Select(x => new { address = x.Address.ToString(), port = x.Port }).OrderBy(x => x.port).ToArray();
        var fivem = DetectFiveMEndpoints();
        var configEndpoints = DetectFiveMConfigEndpoints();
        var interfacePublicIps = localIps.Where(IsPublicIpv4).Distinct().ToArray();
        var externalCandidates = new List<string>();
        if (interfacePublicIps.Length == 0) {
            try {
                using var handler = new SocketsHttpHandler { UseProxy = false, ConnectTimeout = TimeSpan.FromSeconds(3) };
                using var http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(4) };
                foreach (var service in new[] { "https://api.ipify.org", "https://checkip.amazonaws.com", "https://icanhazip.com" }) {
                    try { var value = (await http.GetStringAsync(service)).Trim(); if (IPAddress.TryParse(value, out var parsed) && parsed.AddressFamily == AddressFamily.InterNetwork && IsPublicIpv4(value)) externalCandidates.Add(value); } catch { }
                }
            } catch { }
        }
        var publicIp = interfacePublicIps.FirstOrDefault() ?? externalCandidates.GroupBy(x => x).OrderByDescending(x => x.Count()).Select(x => x.Key).FirstOrDefault();
        var publicIpSource = interfacePublicIps.Length > 0 ? "interface de rede da VPS" : externalCandidates.Count > 0 ? "saída direta da VPS, sem proxy do Windows" : "não disponível";
        var suggested = CreateSuggestedConfig(udpListeners.Select(x => x.port), tcpListeners.Select(x => x.port), current);
        var configuredPublicConflict = configEndpoints.FirstOrDefault(x => x.Port == suggested.PublicPort);
        var reportedFiveM = fivem.Count > 0 ? fivem : configEndpoints.Select(x => new DetectedEndpoint(x.Address, x.Port, x.Port == suggested.PublicPort ? $"CONFLITO no server.cfg: muda endpoint_add_udp para {suggested.GameAddress}:{suggested.GamePort} em {x.File}" : $"server.cfg (servidor desligado): {x.File}")).ToList();
        return new { publicIp, publicIpSource, publicIpCandidates = interfacePublicIps.Concat(externalCandidates).Distinct().ToArray(), localIps, fiveMEndpoints = reportedFiveM, fiveMConfigEndpoints = configEndpoints, configuredPublicConflict, udpListeners, tcpListeners, detectedOnMachine = Environment.MachineName, detectedAt = DateTimeOffset.UtcNow, processPath = Environment.ProcessPath, suggested = new { suggested.PublicBindAddress, suggested.PublicPort, suggested.GameAddress, suggested.GamePort, suggested.PanelBindAddress, suggested.PanelPort } };
    }
    public static ShieldConfig CreateSuggestedConfig() { var udp = IPGlobalProperties.GetIPGlobalProperties().GetActiveUdpListeners(); var tcp = IPGlobalProperties.GetIPGlobalProperties().GetActiveTcpListeners(); return CreateSuggestedConfig(udp.Select(x => x.Port), tcp.Select(x => x.Port)); }
    private static ShieldConfig CreateSuggestedConfig(IEnumerable<int> udpPorts, IEnumerable<int> tcpPorts, ShieldConfig? current = null) { var udp = udpPorts.ToHashSet(); var tcp = tcpPorts.ToHashSet(); if (current?.ProtectionEnabled == true) udp.Remove(current.PublicPort); var preferredPublic = current?.PublicPort is > 0 ? current.PublicPort : 30120; var publicPort = udp.Contains(preferredPublic) ? FirstFreePort(udp, preferredPublic, -1) : preferredPublic; var preferredInternal = current?.GamePort is > 0 && current.GamePort != publicPort ? current.GamePort : 30121; var gamePort = udp.Contains(preferredInternal) ? FirstFreePort(udp, Math.Max(30121, preferredInternal), publicPort) : preferredInternal; var panelPort = current?.PanelPort is > 0 ? current.PanelPort : FirstFreePort(tcp, 8080, -1); var detected = MachineNetwork.GetRequiredPrimaryIpv4(); return new ShieldConfig(PublicBindAddress: detected, PublicPort: publicPort, GameAddress: detected, GamePort: gamePort, PanelBindAddress: detected, PanelPort: panelPort); }
    private static int FirstFreePort(HashSet<int> occupied, int preferred, int excluded) { for (var port = preferred; port <= 65535; port++) if (port != excluded && !occupied.Contains(port)) return port; return preferred; }
    private static bool IsPublicIpv4(string value) { if (!IPAddress.TryParse(value, out var ip) || ip.AddressFamily != AddressFamily.InterNetwork) return false; var b = ip.GetAddressBytes(); return b[0] != 0 && b[0] != 10 && b[0] != 127 && !(b[0] == 169 && b[1] == 254) && !(b[0] == 172 && b[1] is >= 16 and <= 31) && !(b[0] == 192 && b[1] == 168) && !(b[0] == 100 && b[1] is >= 64 and <= 127) && b[0] < 224; }
    private static List<DetectedConfigEndpoint> DetectFiveMConfigEndpoints() {
        var result = new List<DetectedConfigEndpoint>();
        foreach (var file in FindServerConfigFiles().Take(30)) {
            try {
                foreach (var line in File.ReadLines(file)) {
                    var match = Regex.Match(line, "^\\s*endpoint_add_udp\\s+[\\\"'](?<address>[^\\\"']+):(?<port>\\d+)[\\\"']", RegexOptions.IgnoreCase);
                    if (!match.Success || !int.TryParse(match.Groups["port"].Value, out var port) || port is < 1 or > 65535) continue;
                    result.Add(new(match.Groups["address"].Value, port, file));
                }
            } catch { }
        }
        return result.GroupBy(x => $"{x.File}|{x.Address}|{x.Port}", StringComparer.OrdinalIgnoreCase).Select(x => x.First()).ToList();
    }
    private static IEnumerable<string> FindServerConfigFiles() {
        var roots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (Directory.Exists(AppContext.BaseDirectory)) roots.Add(AppContext.BaseDirectory);
        foreach (var drive in DriveInfo.GetDrives().Where(x => x.IsReady && x.DriveType == DriveType.Fixed)) {
            foreach (var name in new[] { "txData", "FXServer", "FiveM", "Servers", "Server" }) { var path = Path.Combine(drive.RootDirectory.FullName, name); if (Directory.Exists(path)) roots.Add(path); }
            var users = Path.Combine(drive.RootDirectory.FullName, "Users");
            if (Directory.Exists(users)) { try { foreach (var profile in Directory.EnumerateDirectories(users)) { var txData = Path.Combine(profile, "txData"); if (Directory.Exists(txData)) roots.Add(txData); } } catch { } }
        }
        foreach (var root in roots) { IEnumerable<string> files; try { files = Directory.EnumerateFiles(root, "server.cfg", SearchOption.AllDirectories).Take(20).ToArray(); } catch { continue; } foreach (var file in files) yield return file; }
    }
    private static List<DetectedEndpoint> DetectFiveMEndpoints() { var result = new List<DetectedEndpoint>(); try { using var p = Process.Start(new ProcessStartInfo("netstat", "-ano -p udp") { RedirectStandardOutput = true, CreateNoWindow = true, UseShellExecute = false }); var output = p!.StandardOutput.ReadToEnd(); p.WaitForExit(3000); foreach (var line in output.Split('\n')) { var parts = line.Split(' ', StringSplitOptions.RemoveEmptyEntries); if (parts.Length < 3 || !parts[0].Equals("UDP", StringComparison.OrdinalIgnoreCase) || !int.TryParse(parts[^1], out var pid)) continue; string name; try { name = Process.GetProcessById(pid).ProcessName; } catch { continue; } if (!name.Contains("FXServer", StringComparison.OrdinalIgnoreCase) && !name.Contains("FiveM", StringComparison.OrdinalIgnoreCase)) continue; var endpoint = parts[1]; var split = endpoint.LastIndexOf(':'); if (split > 0 && int.TryParse(endpoint[(split + 1)..], out var port)) result.Add(new(endpoint[..split], port, name)); } } catch { } return result; }
}
public sealed class ShieldState(bool activated, bool configured, PanelIntegrityReport integrity) {
    public ConcurrentDictionary<string, BanEntry> Bans { get; } = new(); public ConcurrentQueue<SecurityEvent> History { get; } = new();
    public long Allowed, Blocked; public readonly ConcurrentDictionary<string, RateWindow> Rates = new();
    private int udpListening, tcpListening; public bool IsActivated { get; set; } = activated; public bool IsConfigured { get; set; } = configured; public bool UdpListening { get => Volatile.Read(ref udpListening) == 1; set => Volatile.Write(ref udpListening, value ? 1 : 0); } public bool TcpListening { get => Volatile.Read(ref tcpListening) == 1; set => Volatile.Write(ref tcpListening, value ? 1 : 0); } public bool IsListening { get => UdpListening && TcpListening; set { UdpListening = value; TcpListening = value; } }
    public bool IntegrityValid { get; } = integrity.Valid; public string IntegrityMessage { get; } = integrity.Message; public string? StartupError { get; set; }
    public long TcpAccepted, TcpRejected, TcpActive; public object Snapshot() => new { Allowed = Interlocked.Read(ref Allowed), Blocked = Interlocked.Read(ref Blocked), Banned = Bans.Count, ActiveIps = Rates.Count, TcpAccepted = Interlocked.Read(ref TcpAccepted), TcpRejected = Interlocked.Read(ref TcpRejected), TcpActive = Interlocked.Read(ref TcpActive), UdpListening, TcpListening, TimestampUnixMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), Activated = IsActivated, Configured = IsConfigured, Listening = IsListening, Mode = !IntegrityValid ? "tampered" : IsActivated ? (IsListening ? "active" : "error") : "pending", IntegrityValid, IntegrityMessage, StartupError, Recent = History.TakeLast(20) };
    public int HistoryLimit { get; set; } = 500;
    public void AddHistory(string message, string level = "info") { History.Enqueue(new(DateTimeOffset.Now, level, message)); RuntimeDiagnostics.Event(level.ToUpperInvariant(), "SECURITY", message); while (History.Count > HistoryLimit) History.TryDequeue(out _); }
    public void Unban(string ip) { if (Bans.TryRemove(ip, out _)) AddHistory($"Blacklist removida: {ip}"); }
}
public sealed class RateWindow { public long Second = DateTimeOffset.UtcNow.ToUnixTimeSeconds(); public int Count; public int Strikes; }
public sealed class LogHub : Hub { }
public sealed class UdpShieldWorker(ConfigStore config, ShieldState state, IHubContext<LogHub> hub, ILogger<UdpShieldWorker> logger) : BackgroundService {
    private readonly ConcurrentDictionary<string, ClientSession> sessions = new();
    protected override async Task ExecuteAsync(CancellationToken stop) { state.HistoryLimit = config.Current.HistoryLimit; if (!state.IntegrityValid) { state.IsActivated = false; state.AddHistory("BLOQUEIO DE INTEGRIDADE: termos, PayPal ou Discord foram removidos ou alterados", "danger"); logger.LogCritical("UDP Shield bloqueado: {Reason}", state.IntegrityMessage); return; } if (!config.Current.ProtectionEnabled || !config.Current.ConfigurationConfirmed || !string.Equals(config.Current.ConfiguredForMachine, Environment.MachineName, StringComparison.OrdinalIgnoreCase)) { state.IsActivated = false; state.AddHistory("Estado pendente: confirma a configuração nesta máquina e liga a proteção no painel"); return; } UdpClient udp; try { udp = new UdpClient(new IPEndPoint(IPAddress.Parse(config.Current.PublicBindAddress), config.Current.PublicPort)); } catch (Exception ex) when (ex is SocketException or ArgumentException) { state.UdpListening = false; state.StartupError = ex is SocketException socket && socket.SocketErrorCode == SocketError.AddressAlreadyInUse ? $"A porta UDP {config.Current.PublicPort} já está ocupada. O FXServer deve usar a porta interna {config.Current.GamePort}." : $"Falha ao abrir {config.Current.PublicBindAddress}:{config.Current.PublicPort}: {ex.Message}"; state.AddHistory($"ERRO DE ATIVAÇÃO: {state.StartupError}", "danger"); logger.LogError(ex, "Falha ao iniciar o listener UDP"); return; } using (udp) { state.StartupError = null; state.UdpListening = true; logger.LogInformation("UDP Shield em {Address}:{Port}, FiveM em {GameAddress}:{GamePort}", config.Current.PublicBindAddress, config.Current.PublicPort, config.Current.GameAddress, config.Current.GamePort);
        while (!stop.IsCancellationRequested) { UdpReceiveResult packet; try { packet = await udp.ReceiveAsync(stop); } catch (OperationCanceledException) { break; } var ip = packet.RemoteEndPoint.Address.ToString(); var now = DateTimeOffset.UtcNow; if (state.Bans.TryGetValue(ip, out var ban) && ban.ExpiresAt > now) { await Block(ip, "IP banido", stop); continue; } state.Bans.TryRemove(ip, out _);
            if (packet.Buffer.Length > config.Current.MaxPacketBytes) { await Ban(ip, packet.RemoteEndPoint, "Pacote demasiado grande", now, stop); continue; } var rate = state.Rates.GetOrAdd(ip, _ => new()); var sec = now.ToUnixTimeSeconds(); if (rate.Second != sec) { rate.Strikes = rate.Count > config.Current.PacketsPerSecond ? rate.Strikes + 1 : 0; rate.Second = sec; rate.Count = 0; } rate.Count++; if (rate.Count > config.Current.BurstPacketsPerSecond || rate.Strikes >= config.Current.AnomalySeconds) { await Ban(ip, packet.RemoteEndPoint, rate.Count > config.Current.BurstPacketsPerSecond ? "Pico UDP anormal" : "Tráfego excessivo persistente", now, stop); continue; }
            var key = packet.RemoteEndPoint.ToString(); var session = sessions.GetOrAdd(key, sessionKey => new ClientSession(packet.RemoteEndPoint, udp, config, stop, () => sessions.TryRemove(key, out var _)));
            session.Touch(); Interlocked.Increment(ref state.Allowed); await session.SendAsync(packet.Buffer, stop); if (state.Rates.Count > 100_000) foreach (var x in state.Rates.Where(x => x.Value.Second < sec - 2).Take(5000)) state.Rates.TryRemove(x.Key, out _);
        }
        foreach (var session in sessions.Values) session.Dispose(); state.UdpListening = false; }
    }
    async Task Block(string ip, string reason, CancellationToken ct) { Interlocked.Increment(ref state.Blocked); state.AddHistory($"{ip}: {reason}", "danger"); try { await hub.Clients.All.SendAsync("securityEvent", new { ip, reason, at = DateTimeOffset.Now }, ct); } catch { } }
    async Task Ban(string ip, IPEndPoint endpoint, string reason, DateTimeOffset now, CancellationToken ct) { state.Bans[ip] = new(ip, reason, now.AddSeconds(config.Current.BanSeconds)); if (sessions.TryRemove(endpoint.ToString(), out var session)) session.Dispose(); await Block(ip, reason, ct); }
}
public sealed class TcpShieldWorker(ConfigStore config, ShieldState state, IHubContext<LogHub> hub, ILogger<TcpShieldWorker> logger) : BackgroundService {
    private readonly ConcurrentDictionary<string, TcpRateWindow> rates = new();
    private readonly SemaphoreSlim connectionSlots = new(2048, 2048);
    protected override async Task ExecuteAsync(CancellationToken stop) {
        if (!state.IntegrityValid || !config.Current.ProtectionEnabled || !config.Current.ConfigurationConfirmed || !string.Equals(config.Current.ConfiguredForMachine, Environment.MachineName, StringComparison.OrdinalIgnoreCase)) return;
        var listener = new TcpListener(IPAddress.Parse(config.Current.PublicBindAddress), config.Current.PublicPort);
        try { listener.Start(512); }
        catch (Exception ex) when (ex is SocketException or ArgumentException) {
            state.TcpListening = false;
            state.StartupError = $"Falha ao abrir TCP {config.Current.PublicBindAddress}:{config.Current.PublicPort}: {ex.Message}";
            state.AddHistory($"ERRO TCP: {state.StartupError}", "danger");
            logger.LogError(ex, "Falha ao iniciar o listener TCP");
            return;
        }
        state.TcpListening = true;
        logger.LogInformation("TCP Shield em {Address}:{Port}, FiveM em {GameAddress}:{GamePort}", config.Current.PublicBindAddress, config.Current.PublicPort, config.Current.GameAddress, config.Current.GamePort);
        try {
            while (!stop.IsCancellationRequested) {
                TcpClient client;
                try { client = await listener.AcceptTcpClientAsync(stop); }
                catch (OperationCanceledException) { break; }
                catch (Exception ex) { logger.LogError(ex, "Falha ao aceitar ligacao TCP"); continue; }
                if (!connectionSlots.Wait(0)) { client.Dispose(); Interlocked.Increment(ref state.TcpRejected); logger.LogWarning("Ligacao TCP rejeitada: limite global atingido"); continue; }
                _ = HandleAsync(client, stop);
            }
        } finally {
            listener.Stop();
            state.TcpListening = false;
            logger.LogInformation("Listener TCP parado");
        }
    }
    private async Task HandleAsync(TcpClient client, CancellationToken stop) {
        var activeCounted = false;
        try {
            using (client) {
                var remote = client.Client.RemoteEndPoint as IPEndPoint;
                var ip = remote?.Address.ToString() ?? "unknown";
                var now = DateTimeOffset.UtcNow;
                if (state.Bans.TryGetValue(ip, out var ban) && ban.ExpiresAt > now) { Interlocked.Increment(ref state.TcpRejected); return; }
                var rate = rates.GetOrAdd(ip, _ => new());
                var reject = false;
                lock (rate) {
                    var second = now.ToUnixTimeSeconds();
                    if (rate.Second != second) { rate.Second = second; rate.Count = 0; }
                    rate.Count++;
                    reject = rate.Count > Math.Max(10, config.Current.PacketsPerSecond / 4);
                }
                if (reject) {
                    var reason = "Pico TCP anormal";
                    state.Bans[ip] = new(ip, reason, now.AddSeconds(config.Current.BanSeconds));
                    state.AddHistory($"{ip}: {reason}", "danger");
                    Interlocked.Increment(ref state.TcpRejected);
                    try { await hub.Clients.All.SendAsync("securityEvent", new { ip, reason, at = now }, stop); } catch { }
                    logger.LogWarning("TCP bloqueado para {Ip}: excesso de ligacoes", ip);
                    return;
                }
                using var upstream = new TcpClient { NoDelay = true };
                client.NoDelay = true;
                using var connectTimeout = CancellationTokenSource.CreateLinkedTokenSource(stop);
                connectTimeout.CancelAfter(TimeSpan.FromSeconds(5));
                await upstream.ConnectAsync(IPAddress.Parse(config.Current.GameAddress), config.Current.GamePort, connectTimeout.Token);
                Interlocked.Increment(ref state.TcpAccepted);
                Interlocked.Increment(ref state.TcpActive);
                activeCounted = true;
                var clientStream = client.GetStream();
                var upstreamStream = upstream.GetStream();
                var toGame = clientStream.CopyToAsync(upstreamStream, 65536, stop);
                var toClient = upstreamStream.CopyToAsync(clientStream, 65536, stop);
                await Task.WhenAny(toGame, toClient);
            }
        } catch (OperationCanceledException) { }
        catch (SocketException ex) { logger.LogWarning(ex, "Falha na ligacao TCP ao FiveM"); }
        catch (IOException ex) { logger.LogInformation("Ligacao TCP terminada: {Message}", ex.Message); }
        catch (Exception ex) { logger.LogError(ex, "Erro inesperado no proxy TCP"); }
        finally { if (activeCounted) Interlocked.Decrement(ref state.TcpActive); connectionSlots.Release(); }
    }
}
public sealed class TcpRateWindow { public long Second = DateTimeOffset.UtcNow.ToUnixTimeSeconds(); public int Count; }

public sealed class ClientSession : IDisposable {
    private readonly UdpClient upstream = new(); private readonly IPEndPoint client; private readonly UdpClient listener; private readonly Action expired; private long lastSeen = Environment.TickCount64; private readonly CancellationTokenSource lifetime;
    private readonly int idleSeconds;
    public ClientSession(IPEndPoint client, UdpClient listener, ConfigStore config, CancellationToken stop, Action expired) { this.client = client; this.listener = listener; this.expired = expired; idleSeconds = config.Current.SessionIdleSeconds; lifetime = CancellationTokenSource.CreateLinkedTokenSource(stop); upstream.Connect(IPAddress.Parse(config.Current.GameAddress), config.Current.GamePort); _ = ReceiveRepliesAsync(); }
    public void Touch() => Interlocked.Exchange(ref lastSeen, Environment.TickCount64);
    public ValueTask<int> SendAsync(byte[] data, CancellationToken ct) => upstream.SendAsync(data, ct);
    private async Task ReceiveRepliesAsync() { try { while (!lifetime.IsCancellationRequested) { var receive = upstream.ReceiveAsync(lifetime.Token).AsTask(); var idle = Task.Delay(TimeSpan.FromSeconds(idleSeconds), lifetime.Token); if (await Task.WhenAny(receive, idle) != receive) { if (Environment.TickCount64 - Interlocked.Read(ref lastSeen) >= idleSeconds * 1000L) break; continue; } var reply = await receive; await listener.SendAsync(reply.Buffer, client, lifetime.Token); } } catch (OperationCanceledException) { } catch (ObjectDisposedException) { } finally { expired(); Dispose(); } }
    public void Dispose() { if (!lifetime.IsCancellationRequested) lifetime.Cancel(); upstream.Dispose(); lifetime.Dispose(); }
}
