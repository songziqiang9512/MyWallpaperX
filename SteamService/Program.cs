using System.Text.Json;
using System.Text.Json.Serialization;

namespace SteamService;

internal sealed class ProtocolWriter
{
    // 序列化选项不可变且线程安全，提为静态缓存；配置与逐次构造完全一致（WhenWritingNull）。
    private static readonly JsonSerializerOptions serializerOptions = new()
    {
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };

    private readonly object gate = new();

    public void Send(object payload)
    {
        var json = JsonSerializer.Serialize(payload, serializerOptions);
        lock (gate) { Console.Out.WriteLine(json); Console.Out.Flush(); }
    }

#if DEBUG
    public void SendDiagnostic(string text)
    {
        Console.Error.WriteLine(ProtocolRedactor.Redact(text));
    }
#endif
}

internal static class Program
{
    private static readonly ProtocolWriter writer = new();
    private static readonly TerminalTracker terminals = new();

    private static async Task<int> Main(string[] args)
    {
#if DEBUG
        // SK0.1 探针模式：独立于产品 NDJSON 服务循环，仅开发验证使用。
        if (args.Length > 0 && args[0] == "probe")
        {
            return await Probe.ProbeHost.RunAsync(args[1..]).ConfigureAwait(false);
        }
        if (args.Length > 0 && args[0] == "selftest")
        {
            if (args.Length > 1 && args[1] == "query") return SteamSession.RunQuerySelfTest();
            if (args.Length > 1 && args[1] == "download") return DownloadSelfTest.Run();
            if (args.Length > 1 && args[1] == "staging") return WorkshopStagingSelfTest.Run();
            if (args.Length > 1 && args[1] == "manifest") return WorkshopManifestSelfTest.Run();
            if (args.Length > 1 && args[1] == "auth")
            {
                return AuthSelfTest.Run();
            }
            return await ProtocolSelfTest.RunAsync(args.Length > 2 ? args[2..] : []).ConfigureAwait(false);
        }
#endif
        if (args.Length != 0) return 2;
        try { return await RunServiceAsync().ConfigureAwait(false); }
        finally { await steamSession.DisposeAsync().ConfigureAwait(false); }
    }

    // §6 服务循环：有界帧读取 → envelope 解码 → 命令 dispatch 分离。
    // 解析失败/超长帧有界关闭，不锁死；terminal 每 requestId 至多一个。
    // 异步命令（认证 + 查询族）的 terminal 由会话在完成时发送，循环不预占 requestId。
    // 分类事实源：script/tests/fixtures/steam-protocol/commands.json（asyncDispatch）。
    internal static readonly HashSet<string> AsyncCommands = new()
    {
        "loginPassword", "loginQR", "restoreSession",
        "queryBrowse", "queryDetails", "queryAuthor",
        "listSubscriptions", "listFavorites", "querySubscriptionStates",
        "setSubscription", "startDownload", "cancelDownload",
    };

    // 账号 epoch 入口表：这些命令必须携带严格递增的 accountEpoch，否则入口 cancelled 拒绝。
    // 分类事实源：commands.json（helperEpochEntryGate）；自检做相等断言。
    internal static readonly HashSet<string> EpochEntryGateCommands = new()
    {
        "loginPassword", "loginQR", "restoreSession", "logout",
    };

    private static readonly SteamSession steamSession = new(writer, terminals);

    private static async Task<int> RunServiceAsync()
    {
        steamSession.ProcessEpoch = 1;
        writer.Send(ProtocolMessages.Ready(
            1, ["ping", "shutdown", SteamSession.StagingAcknowledgementCapability,
                SteamSession.TrendDaysCapability, WorkshopCdnTransfer.Capability]));

        using var stdin = Console.OpenStandardInput();
        var reader = new FrameReader(stdin);
        while (true)
        {
            string? frame;
            try
            {
                frame = await reader.ReadFrameAsync(CancellationToken.None).ConfigureAwait(false);
            }
            catch (Exception error)
            {
#if DEBUG
                writer.SendDiagnostic($"frame read failed: {error.Message}");
#else
                _ = error;
#endif
                return 1;
            }
            if (frame == null)
            {
                // EOF 或超长帧：有界结束；超长帧向对端回报协议错误。
                if (reader.LastOutcome == FrameReader.ReadOutcome.Overlong)
                {
                    writer.Send(ProtocolMessages.ResultError(
                        "", "protocolMismatch", "frame exceeded 1 MiB limit", 1));
                }
                return 0;
            }

            var decode = ProtocolDecode.Parse(frame);
            if (!decode.Ok)
            {
                writer.Send(ProtocolMessages.ResultError(
                    decode.RequestId ?? "", decode.ErrorCode!, ProtocolRedactor.Redact(decode.Error!), 1));
                // 协议失配后有界关闭：帧边界已不可信。
                return 1;
            }
            if (decode.Type != "request") continue;

            var requestId = decode.RequestId!;
            var admission = terminals.TryAccept(requestId, ProtocolLimits.IsControlCommand(decode.Command!));
            if (admission == TerminalTracker.Admission.Duplicate) continue;
            if (admission == TerminalTracker.Admission.AtCapacity)
            {
                if (terminals.TryBegin(requestId))
                    writer.Send(ProtocolMessages.ResultError(requestId, "rateLimited", "request capacity exceeded", 1));
                continue;
            }
            if (EpochEntryGateCommands.Contains(decode.Command!))
            {
                if (decode.AccountEpoch is not { } epoch || !steamSession.AdvanceAccountEpoch(epoch))
                {
                    if (terminals.TryBegin(requestId))
                        writer.Send(ProtocolMessages.ResultError(requestId, "cancelled", "stale account epoch", 1));
                    continue;
                }
            }
            if (AsyncCommands.Contains(decode.Command!))
            {
                try { DispatchAuthCommand(decode, requestId); }
                catch (ArgumentException error)
                {
                    if (terminals.TryBegin(requestId))
                        writer.Send(ProtocolMessages.ResultError(requestId, "protocolMismatch",
                            ProtocolRedactor.Redact(error.Message), 1));
                }
                continue;
            }
            if (!terminals.TryBegin(requestId))
            {
#if DEBUG
                writer.SendDiagnostic($"duplicate requestId suppressed: {requestId}");
#endif
                continue;
            }

            switch (decode.Command)
            {
                case "ping":
                    writer.Send(ProtocolMessages.ResultOk(requestId, new { pong = true }, 1));
                    break;
                case "shutdown":
                    writer.Send(ProtocolMessages.ResultOk(requestId, new { shuttingDown = true }, 1));
                    return 0;
                case "submitChallenge":
                {
                    var code = decode.PayloadString("code");
                    var attemptId = decode.AuthAttemptId;
                    if (code is { Length: > 0 } && attemptId is { Length: > 0 }
                        && steamSession.SubmitChallenge(attemptId, code))
                    {
                        writer.Send(ProtocolMessages.ResultOk(requestId, new { accepted = true }, 1));
                    }
                    else
                    {
                        writer.Send(ProtocolMessages.ResultOk(requestId, new { accepted = false }, 1));
                    }
                    break;
                }
                case "cancelAuthentication":
                {
                    var cancelled = decode.AuthAttemptId is { Length: > 0 } attemptId
                        && steamSession.CancelAuthentication(attemptId);
                    writer.Send(ProtocolMessages.ResultOk(requestId, new { cancelled }, 1));
                    break;
                }
                case "acknowledgeDownloadStaging":
                {
                    var jobId = decode.StringField("jobId");
                    var path = decode.PayloadString("stagingPath");
                    var manifestId = decode.PayloadString("manifestId");
                    var device = decode.PayloadString("stagingDevice");
                    var inode = decode.PayloadString("stagingInode");
                    var birthSeconds = decode.PayloadString("stagingBirthSeconds");
                    var birthNanoseconds = decode.PayloadString("stagingBirthNanoseconds");
                    if (string.IsNullOrEmpty(jobId) || string.IsNullOrEmpty(path)
                        || string.IsNullOrEmpty(manifestId) || string.IsNullOrEmpty(device)
                        || string.IsNullOrEmpty(inode) || string.IsNullOrEmpty(birthSeconds)
                        || string.IsNullOrEmpty(birthNanoseconds) || !Path.IsPathRooted(path))
                    {
                        writer.Send(ProtocolMessages.ResultError(requestId, "protocolMismatch",
                            "acknowledgeDownloadStaging requires the complete staging identity",
                            1, decode.AccountEpoch));
                        break;
                    }
                    var acknowledged = steamSession.AcknowledgeDownloadStaging(
                        jobId, path, manifestId, device, inode, birthSeconds, birthNanoseconds,
                        decode.AccountEpoch);
                    writer.Send(ProtocolMessages.ResultOk(
                        requestId, new { acknowledged }, 1, decode.AccountEpoch));
                    break;
                }
                case "logout":
                    steamSession.Logout(requestId);
                    break;
                default:
                    writer.Send(ProtocolMessages.ResultError(
                        requestId, "protocolMismatch", $"unknown command: {decode.Command}", 1));
                    break;
            }
        }
    }

    private static void DispatchAuthCommand(ProtocolDecode decode, string requestId)
    {
        switch (decode.Command)
        {
            case "loginPassword":
            {
                var username = decode.PayloadString("username");
                var password = decode.PrivateString("password");
                if (string.IsNullOrEmpty(username) || string.IsNullOrEmpty(password))
                {
                    if (!terminals.TryBegin(requestId)) return;
                    writer.Send(ProtocolMessages.ResultError(
                        requestId, "protocolMismatch",
                        "loginPassword requires payload.username and private.password", 1));
                    return;
                }
                steamSession.BeginLoginPassword(requestId, username, password, decode.AuthAttemptId);
                return;
            }
            case "loginQR":
                steamSession.BeginLoginQR(requestId, decode.AuthAttemptId);
                return;
            case "restoreSession":
            {
                var token = decode.PrivateString("refreshToken");
                if (string.IsNullOrEmpty(token))
                {
                    if (!terminals.TryBegin(requestId)) return;
                    writer.Send(ProtocolMessages.ResultError(
                        requestId, "protocolMismatch",
                        "restoreSession requires private.refreshToken", 1));
                    return;
                }
                steamSession.BeginRestore(requestId, token, decode.PayloadString("accountName"), decode.AuthAttemptId);
                return;
            }
            case "queryBrowse":
            {
                var trendDays = decode.PayloadUInt("days");
                if (decode.HasPayloadField("days") && trendDays is null)
                {
                    if (!terminals.TryBegin(requestId)) return;
                    writer.Send(ProtocolMessages.ResultError(
                        requestId, "protocolMismatch", "queryBrowse payload.days must be an unsigned integer", 1));
                    return;
                }
                steamSession.BeginQueryBrowse(
                    requestId,
                    decode.PayloadString("sort") ?? "trend",
                    decode.PayloadUInt("page") ?? 1,
                    decode.PayloadStringArray("tags"),
                    decode.PayloadString("search"),
                    trendDays,
                    decode.PayloadStringArrayArray("tagGroups"));
                return;
            }
            case "queryDetails":
            {
                var ids = decode.PayloadULongArray("ids");
                if (ids.Length == 0)
                {
                    if (!terminals.TryBegin(requestId)) return;
                    writer.Send(ProtocolMessages.ResultError(
                        requestId, "protocolMismatch", "queryDetails requires payload.ids", 1));
                    return;
                }
                steamSession.BeginQueryDetails(requestId, ids);
                return;
            }
            case "queryAuthor":
            {
                var creator = decode.PayloadString("creatorSteamId");
                if (creator == null || !ulong.TryParse(creator, out var creatorId) || creatorId == 0)
                {
                    if (!terminals.TryBegin(requestId)) return;
                    writer.Send(ProtocolMessages.ResultError(
                        requestId, "protocolMismatch", "queryAuthor requires payload.creatorSteamId", 1));
                    return;
                }
                steamSession.BeginQueryAuthor(requestId, creatorId, decode.PayloadUInt("page") ?? 1);
                return;
            }
            case "setSubscription":
            {
                var workshopId = decode.PayloadString("workshopId");
                var desiredState = decode.PayloadString("desiredState");
                if (workshopId == null || !ulong.TryParse(workshopId, out var subscribeId)
                    || (desiredState != "subscribe" && desiredState != "unsubscribe"))
                {
                    if (!terminals.TryBegin(requestId)) return;
                    writer.Send(ProtocolMessages.ResultError(
                        requestId, "protocolMismatch",
                        "setSubscription requires payload.workshopId and payload.desiredState=subscribe|unsubscribe", 1));
                    return;
                }
                steamSession.BeginSetSubscription(requestId, subscribeId, desiredState == "subscribe", decode.AccountEpoch);
                return;
            }
            case "startDownload":
            {
                var workshopId = decode.PayloadString("workshopId");
                var jobId = decode.StringField("jobId");
                var stagingRoot = decode.PayloadString("stagingRoot");
                var resumeStagingPath = decode.PayloadString("resumeStagingPath");
                var resumeManifestText = decode.PayloadString("resumeManifestId");
                var resumeDeviceText = decode.PayloadString("resumeStagingDevice");
                var resumeInodeText = decode.PayloadString("resumeStagingInode");
                var resumeBirthSecondsText = decode.PayloadString("resumeStagingBirthSeconds");
                var resumeBirthNanosecondsText = decode.PayloadString("resumeStagingBirthNanoseconds");
                ulong? resumeManifestId = null;
                int? resumeStagingDevice = null;
                ulong? resumeStagingInode = null;
                long? resumeStagingBirthSeconds = null;
                long? resumeStagingBirthNanoseconds = null;
                var hasResumePath = !string.IsNullOrEmpty(resumeStagingPath);
                var hasResumeManifest = !string.IsNullOrEmpty(resumeManifestText);
                var hasResumeDevice = !string.IsNullOrEmpty(resumeDeviceText);
                var hasResumeInode = !string.IsNullOrEmpty(resumeInodeText);
                var hasResumeBirthSeconds = !string.IsNullOrEmpty(resumeBirthSecondsText);
                var hasResumeBirthNanoseconds = !string.IsNullOrEmpty(resumeBirthNanosecondsText);
                if (hasResumeManifest && ulong.TryParse(resumeManifestText, out var parsedManifest)
                    && parsedManifest > 0)
                {
                    resumeManifestId = parsedManifest;
                }
                if (hasResumeDevice && int.TryParse(resumeDeviceText, out var parsedDevice)
                    && parsedDevice >= 0)
                {
                    resumeStagingDevice = parsedDevice;
                }
                if (hasResumeInode && ulong.TryParse(resumeInodeText, out var parsedInode)
                    && parsedInode > 0)
                {
                    resumeStagingInode = parsedInode;
                }
                if (hasResumeBirthSeconds && long.TryParse(resumeBirthSecondsText, out var parsedBirthSeconds)
                    && parsedBirthSeconds > 0)
                {
                    resumeStagingBirthSeconds = parsedBirthSeconds;
                }
                if (hasResumeBirthNanoseconds
                    && long.TryParse(resumeBirthNanosecondsText, out var parsedBirthNanoseconds)
                    && parsedBirthNanoseconds is >= 0 and < 1_000_000_000)
                {
                    resumeStagingBirthNanoseconds = parsedBirthNanoseconds;
                }
                if (workshopId == null || !ulong.TryParse(workshopId, out var downloadId)
                    || string.IsNullOrEmpty(jobId) || string.IsNullOrEmpty(stagingRoot)
                    || hasResumePath != hasResumeManifest
                    || hasResumePath != hasResumeDevice
                    || hasResumePath != hasResumeInode
                    || hasResumePath != hasResumeBirthSeconds
                    || hasResumePath != hasResumeBirthNanoseconds
                    || hasResumeManifest && resumeManifestId == null
                    || hasResumeDevice && resumeStagingDevice == null
                    || hasResumeInode && resumeStagingInode == null
                    || hasResumeBirthSeconds && resumeStagingBirthSeconds == null
                    || hasResumeBirthNanoseconds && resumeStagingBirthNanoseconds == null
                    || hasResumePath && !Path.IsPathRooted(resumeStagingPath!))
                {
                    // 异步命令不预占 requestId，但校验失败的 terminal 在此发送：
                    // 经 TryBegin 保证重复 requestId 不双发 terminal（§6）。
                    if (!terminals.TryBegin(requestId)) return;
                    writer.Send(ProtocolMessages.ResultError(
                        requestId, "protocolMismatch",
                        "startDownload requires workshopId, jobId, stagingRoot and a complete valid resume identity", 1));
                    return;
                }
                steamSession.BeginStartDownload(requestId, jobId, downloadId, stagingRoot, decode.AccountEpoch,
                    resumeStagingPath, resumeManifestId, resumeStagingDevice, resumeStagingInode,
                    resumeStagingBirthSeconds, resumeStagingBirthNanoseconds);
                return;
            }
            case "cancelDownload":
            {
                // 同步收口的异步命令：TryBegin 保证每 requestId 至多一个 terminal。
                if (!terminals.TryBegin(requestId)) return;
                var cancelJobId = decode.StringField("jobId");
                var cancelled = cancelJobId != null && steamSession.CancelDownload(cancelJobId);
                writer.Send(ProtocolMessages.ResultOk(requestId, new { cancelled }, 1));
                return;
            }
            case "listSubscriptions":
                steamSession.BeginListSubscriptions(requestId, decode.PayloadUInt("page") ?? 1, decode.AccountEpoch);
                return;
            case "listFavorites":
                steamSession.BeginListFavorites(requestId, decode.PayloadUInt("page") ?? 1, decode.AccountEpoch);
                return;
            case "querySubscriptionStates":
            {
                var ids = decode.PayloadULongArray("ids");
                if (ids.Length == 0)
                {
                    if (!terminals.TryBegin(requestId)) return;
                    writer.Send(ProtocolMessages.ResultError(
                        requestId, "protocolMismatch", "querySubscriptionStates requires payload.ids", 1));
                    return;
                }
                steamSession.BeginQuerySubscriptionStates(requestId, ids, decode.AccountEpoch);
                return;
            }
        }
    }
}
