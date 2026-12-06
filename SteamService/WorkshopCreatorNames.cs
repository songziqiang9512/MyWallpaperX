using SteamKit2;
using SteamKit2.Internal;
using System.Globalization;
using System.Xml;
using System.Xml.Linq;

namespace SteamService;

internal readonly record struct PublicProfile(string? Name, string? AvatarUrl);

internal sealed partial class SteamSession
{
    private static readonly HttpClient PublicProfiles = new(new SocketsHttpHandler {
        UseCookies = false, AllowAutoRedirect = false,
        PooledConnectionLifetime = TimeSpan.FromMinutes(10),
        ConnectTimeout = TimeSpan.FromSeconds(4)
    }) { Timeout = Timeout.InfiniteTimeSpan };
    private static readonly SemaphoreSlim PublicProfileSlots = new(2, 2);
    private static readonly object CreatorProfileGate = new();
    private static readonly Dictionary<ulong, (PublicProfile Profile, DateTimeOffset Expires)> CreatorProfiles = new();

    // Public profile enrichment is only reached by explicit detail queries.
    // Names and avatars carry no account credentials and are keyed by public
    // SteamID, independently of login state.
    private async Task<IReadOnlyDictionary<ulong, PublicProfile>> ResolveCreatorProfilesAsync(
        IEnumerable<ulong> creators, CancellationToken ct)
    {
        var ids = creators.Where(id => id != 0).Distinct().Take(80).ToArray();
        if (ids.Length == 0) return new Dictionary<ulong, PublicProfile>();
        SteamClient source;
        bool anonymous;
        lock (gate) {
            source = client ?? throw new IOException("Steam connection unavailable.");
            anonymous = isAnonymous;
        }
        var profiles = new Dictionary<ulong, PublicProfile>();
        lock (CreatorProfileGate) {
            foreach (var id in ids)
                if (CreatorProfiles.TryGetValue(id, out var cached) && cached.Expires > DateTimeOffset.UtcNow)
                    profiles[id] = cached.Profile;
        }
        var missing = ids.Where(id => !profiles.ContainsKey(id)).ToArray();
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(6));
        try {
            if (anonymous) {
                var results = await Task.WhenAll(missing.Select(async id =>
                    (ID: id, Profile: await PublicCreatorProfileAsync(id, timeout.Token).ConfigureAwait(false)))).ConfigureAwait(false);
                foreach (var result in results)
                    if (result.Profile is { } profile) profiles[result.ID] = profile;
            } else if (missing.Length > 0) {
                var request = new CPlayer_GetPlayerLinkDetails_Request();
                request.steamids.AddRange(missing);
                AsyncJob<SteamUnifiedMessages.ServiceMethodResponse<CPlayer_GetPlayerLinkDetails_Response>> job;
                lock (gate) {
                    if (!ReferenceEquals(client, source)) throw new OperationCanceledException();
                    job = source.GetRequiredHandler<SteamUnifiedMessages>().CreateService<Player>().GetPlayerLinkDetails(request);
                }
                var result = await job.ToTask().WaitAsync(timeout.Token).ConfigureAwait(false);
                if (result.Result == EResult.OK) {
                    foreach (var account in result.Body.accounts) {
                        var data = account.public_data;
                        if (data != null && ids.Contains(data.steamid)) {
                            var profile = new PublicProfile(
                                ValidCreatorName(data.persona_name),
                                AvatarUrlFromHash(data.sha_digest_avatar));
                            if (profile.Name != null || profile.AvatarUrl != null)
                                profiles[data.steamid] = profile;
                        }
                    }
                }
            }
        } catch (OperationCanceledException) when (!ct.IsCancellationRequested) {
            // Missing public profile data must not discard a valid detail
            // response.
        }
        catch (Exception error) when (error is IOException or SteamRequestFailure or AsyncJobFailedException) {
            // Optional public data failure must not reject the primary detail.
        }
        ct.ThrowIfCancellationRequested();
        lock (gate) {
            if (!ReferenceEquals(client, source)) throw new OperationCanceledException("Steam connection changed.");
        }
        lock (CreatorProfileGate) {
            foreach (var id in missing) {
                if (!profiles.TryGetValue(id, out var profile)) continue;
                if (!CreatorProfiles.ContainsKey(id) && CreatorProfiles.Count >= 512)
                    CreatorProfiles.Remove(CreatorProfiles.Keys.First());
                CreatorProfiles[id] = (profile, DateTimeOffset.UtcNow.AddMinutes(30));
            }
        }
        return profiles;
    }

    private static async Task<PublicProfile?> PublicCreatorProfileAsync(ulong id, CancellationToken ct)
    {
        var acquired = false;
        try {
            await PublicProfileSlots.WaitAsync(ct).ConfigureAwait(false);
            acquired = true;
            using var response = await PublicProfiles.GetAsync(
                $"https://steamcommunity.com/profiles/{id.ToString(CultureInfo.InvariantCulture)}/?xml=1",
                HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode || response.Content.Headers.ContentLength > 131072) return null;
            await using var stream = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
            using var buffer = new MemoryStream();
            var bytes = new byte[8192];
            int count;
            while ((count = await stream.ReadAsync(bytes, ct).ConfigureAwait(false)) > 0) {
                if (buffer.Length + count > 131072) return null;
                buffer.Write(bytes, 0, count);
            }
            buffer.Position = 0;
            return ParsePublicCreatorProfile(buffer, id);
        } catch (Exception error) when (error is HttpRequestException or IOException or XmlException or OperationCanceledException) {
            return null;
        } finally {
            if (acquired) PublicProfileSlots.Release();
        }
    }

    internal static PublicProfile? ParsePublicCreatorProfile(Stream xml, ulong expectedID)
    {
        using var reader = XmlReader.Create(xml, new XmlReaderSettings {
            DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersInDocument = 131072
        });
        var root = XDocument.Load(reader).Root;
        if (root?.Name != "profile" || root.Element("steamID64")?.Value != expectedID.ToString(CultureInfo.InvariantCulture)) return null;
        var profile = new PublicProfile(
            ValidCreatorName(root.Element("steamID")?.Value),
            ValidAvatarUrl(root.Element("avatarMedium")?.Value) ?? ValidAvatarUrl(root.Element("avatarFull")?.Value));
        return profile.Name == null && profile.AvatarUrl == null ? null : profile;
    }

    private static string? AvatarUrlFromHash(byte[]? hash)
    {
        if (hash == null || hash.Length == 0 || hash.All(value => value == 0)) return null;
        return $"https://avatars.steamstatic.com/{Convert.ToHexString(hash).ToLowerInvariant()}_medium.jpg";
    }

    private static string? ValidAvatarUrl(string? raw)
    {
        var value = raw?.Trim();
        if (string.IsNullOrEmpty(value) || value.Length > 512
            || !Uri.TryCreate(value, UriKind.Absolute, out var uri)
            || uri.Scheme != Uri.UriSchemeHttps) return null;
        return value;
    }

    private static string? ValidCreatorName(string? raw)
    {
        var name = raw?.Trim();
        return string.IsNullOrEmpty(name) || name.Length > 128 ? null : name;
    }
}
