using System.Text.Json;
using SteamKit2;
using SteamKit2.Internal;

namespace SteamService;

internal sealed partial class SteamSession
{
    internal static int RunQuerySelfTest()
    {
        int count = 0;
        void Check(bool ok) { if (!ok) throw new Exception("query selftest failed"); count++; }
        Check(new CPublishedFile_QueryFiles_Request().return_metadata == false);
        Check(new CPublishedFile_GetDetails_Request().includemetadata == false);
        foreach (var (result, code) in new[] { (EResult.AccessDenied, "accessDenied"),
            (EResult.RateLimitExceeded, "rateLimited"), (EResult.Timeout, "network"),
            (EResult.FileNotFound, "unsupportedContent") })
        {
            try { RequireQuerySuccess(result); Check(false); }
            catch (SteamRequestFailure error) { Check(ClassifyQueryError(error) == code); }
        }
        RequireQuerySuccess(EResult.OK); count++;
        var valid = new PublishedFileDetails { publishedfileid = 123, creator = 76561198000000000,
            result = 1, consumer_appid = 431960, title = "test" };
        valid.children.Add(new() { publishedfileid = 456 });
        for (int i = 0; i < 12; i++) valid.tags.Add(new() { tag = "tag" + i });
        var files = new[] { valid, new PublishedFileDetails { publishedfileid = 456, result = 9 },
            new PublishedFileDetails { publishedfileid = 789, result = 1, consumer_appid = 1 } };
        var mapped = MapItems(files);
        Check(mapped.Items.Count == 1 && mapped.WrongApp == 1 && mapped.PartialErrors.Count == 1);
        using var item = JsonDocument.Parse(JsonSerializer.Serialize(mapped.Items[0]));
        Check(item.RootElement.GetProperty("tags").GetArrayLength() == 12);
        Check(item.RootElement.GetProperty("creatorSteamId").GetString() == "76561198000000000");
        Check(item.RootElement.TryGetProperty("description", out _)
            && item.RootElement.TryGetProperty("subscriptions", out _));
        Check(item.RootElement.GetProperty("dependencyIds")[0].GetString() == "456");
        Check(!item.RootElement.TryGetProperty("fileType", out _) && !item.RootElement.TryGetProperty("hcontentFile", out _));
        using var partial = JsonDocument.Parse(JsonSerializer.Serialize(mapped.PartialErrors[0]));
        Check(partial.RootElement.GetProperty("publishedfileid").GetString() == "456");
        Check(SortMap["relevance"] == 12 && SortMap["subscriptions"] == 9 && SortMap["updated"] == 21);
        Check(IsValidTrendDays("trend", null));
        Check(IsValidTrendDays("trend", 1));
        Check(IsValidTrendDays("trend", 365));
        Check(!IsValidTrendDays("trend", 0));
        Check(!IsValidTrendDays("trend", 366));
        Check(!IsValidTrendDays("newest", 7));
        Check(!IsValidTrendDays("relevance", 7));
        var named = MapItems([valid], new Dictionary<ulong, string> { [valid.creator] = "海岸作者" });
        using var namedItem = JsonDocument.Parse(JsonSerializer.Serialize(named.Items[0]));
        Check(namedItem.RootElement.GetProperty("creatorName").GetString() == "海岸作者");
        Check(item.RootElement.GetProperty("creatorName").ValueKind == JsonValueKind.Null);
        var creatorNames = new Dictionary<ulong, string> { [valid.creator] = "海岸作者" };
        var withoutMetadata = MapItems(files, creatorNames);
        var baseline = JsonSerializer.Serialize(new { withoutMetadata.Items, withoutMetadata.WrongApp, withoutMetadata.PartialErrors });
        foreach (var file in files) file.metadata = "作者附加数据：不覆盖标题、标签或子项";
        var withMetadata = MapItems(files, creatorNames);
        Check(JsonSerializer.Serialize(new { withMetadata.Items, withMetadata.WrongApp, withMetadata.PartialErrors }) == baseline);
        string? ReadName(string xml, ulong id = 76561198000000000) {
            using var stream = new MemoryStream(System.Text.Encoding.UTF8.GetBytes(xml));
            return ParsePublicCreatorName(stream, id);
        }
        Check(ReadName("<profile><steamID64>76561198000000000</steamID64><steamID><![CDATA[ 海岸 & 作者 ]]></steamID></profile>") == "海岸 & 作者");
        Check(ReadName("<profile><steamID64>76561198000000001</steamID64><steamID>Wrong</steamID></profile>") == null);
        Check(ReadName("<profile><steamID64>76561198000000000</steamID64></profile>") == null);
        Check(ReadName("<profile><steamID64>76561198000000000</steamID64><steamID>   </steamID></profile>") == null);
        Check(ReadName($"<profile><steamID64>76561198000000000</steamID64><steamID>{new string('a', 129)}</steamID></profile>") == null);
        foreach (var xml in new[] { "<profile>", "<!DOCTYPE profile [<!ENTITY name SYSTEM 'file:///etc/passwd'>]><profile><steamID>&name;</steamID></profile>" }) {
            try { ReadName(xml); Check(false); }
            catch (System.Xml.XmlException) { Check(true); }
        }
        Console.WriteLine($"query results/partial IDs/full tags: {count}/{count} PASS (offline)");
        return 0;
    }
}
