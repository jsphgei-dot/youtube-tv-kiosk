# Prints the kiosk troubleshooting log saved under ytkiosk-adlog in the Brave profile
# Reads the profile LevelDB files directly so it works while the kiosk is closed or running
[CmdletBinding()]
param(
    # How many of the newest entries to show and 0 shows all
    [ValidateRange(0, 1000)][int]$Count = 40,

    # Prints the raw entries as JSON
    [switch]$Json,

    # The kiosk's data folder, as given to the launcher's -DataRoot. LOCALAPPDATA YouTubeTVKiosk when not given
    [string]$DataRoot,

    # Kiosk Brave profile folder, the profile folder in the data folder when not given
    [string]$ProfileDir
)

if (-not $DataRoot) { $DataRoot = Join-Path $env:LOCALAPPDATA 'YouTubeTVKiosk' }
if (-not $ProfileDir) { $ProfileDir = Join-Path $DataRoot 'profile' }

$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class YtKioskAdLog
{
    static readonly byte[] LogKey = Encoding.ASCII.GetBytes("_https://www.youtube.com\0\u0001ytkiosk-adlog");
    const int BlockSize = 32768;

    class Newest
    {
        public long Seq = -1;
        public byte[] Value;

        public void Offer(ulong seq, byte[] value)
        {
            if ((long)seq <= Seq) return;
            Seq = (long)seq;
            Value = value;
        }
    }

    static ulong Varint(byte[] data, ref int pos)
    {
        ulong result = 0;
        int shift = 0;
        while (true)
        {
            byte b = data[pos++];
            result |= (ulong)(b & 0x7F) << shift;
            shift += 7;
            if (b < 0x80) return result;
        }
    }

    static byte[] Slice(byte[] data, int start, int length)
    {
        var copy = new byte[length];
        Buffer.BlockCopy(data, start, copy, 0, length);
        return copy;
    }

    static byte[] Unsnappy(byte[] data)
    {
        int pos = 0;
        var output = new byte[(int)Varint(data, ref pos)];
        int outPos = 0;
        while (pos < data.Length)
        {
            int tag = data[pos++];
            int kind = tag & 3;
            int length;
            int offset;
            if (kind == 0)
            {
                length = tag >> 2;
                if (length >= 60)
                {
                    int extra = length - 59;
                    length = 0;
                    for (int i = 0; i < extra; i++) length |= data[pos + i] << (8 * i);
                    pos += extra;
                }
                length += 1;
                Buffer.BlockCopy(data, pos, output, outPos, length);
                pos += length;
                outPos += length;
                continue;
            }
            if (kind == 1)
            {
                length = ((tag >> 2) & 7) + 4;
                offset = ((tag >> 5) << 8) | data[pos];
                pos += 1;
            }
            else if (kind == 2)
            {
                length = (tag >> 2) + 1;
                offset = data[pos] | data[pos + 1] << 8;
                pos += 2;
            }
            else
            {
                length = (tag >> 2) + 1;
                offset = data[pos] | data[pos + 1] << 8 | data[pos + 2] << 16 | data[pos + 3] << 24;
                pos += 4;
            }
            for (int i = 0; i < length; i++, outPos++) output[outPos] = output[outPos - offset];
        }
        return output;
    }

    static bool IsLogKey(byte[] data, int start, int length)
    {
        if (length != LogKey.Length) return false;
        for (int i = 0; i < length; i++) if (data[start + i] != LogKey[i]) return false;
        return true;
    }

    // Write ahead log records hold batches of key and value writes
    static void FromJournal(byte[] data, Newest newest)
    {
        var batches = new List<byte[]>();
        var pending = new MemoryStream();
        int pos = 0;
        while (pos + 7 <= data.Length)
        {
            int left = BlockSize - pos % BlockSize;
            if (left < 7) { pos += left; continue; }
            int length = data[pos + 4] | data[pos + 5] << 8;
            int kind = data[pos + 6];
            if (kind == 0 && length == 0) { pos += left; continue; }
            if (pos + 7 + length > data.Length) break;
            if (kind == 1) batches.Add(Slice(data, pos + 7, length));
            else if (kind == 2) { pending.SetLength(0); pending.Write(data, pos + 7, length); }
            else if (kind == 3) pending.Write(data, pos + 7, length);
            else if (kind == 4) { pending.Write(data, pos + 7, length); batches.Add(pending.ToArray()); pending.SetLength(0); }
            pos += 7 + length;
        }
        foreach (var batch in batches)
        {
            if (batch.Length < 12) continue;
            ulong seq = BitConverter.ToUInt64(batch, 0);
            int p = 12;
            try
            {
                while (p < batch.Length)
                {
                    int kind = batch[p++];
                    int keyLength = (int)Varint(batch, ref p);
                    int keyStart = p;
                    p += keyLength;
                    byte[] value = null;
                    if (kind == 1)
                    {
                        int valueLength = (int)Varint(batch, ref p);
                        value = Slice(batch, p, valueLength);
                        p += valueLength;
                    }
                    if (IsLogKey(batch, keyStart, keyLength)) newest.Offer(seq, value);
                    seq++;
                }
            }
            catch (IndexOutOfRangeException) { }
            catch (ArgumentException) { }
        }
    }

    static byte[] ReadBlock(byte[] data, int offset, int size)
    {
        var block = Slice(data, offset, size);
        return data[offset + size] == 1 ? Unsnappy(block) : block;
    }

    static IEnumerable<KeyValuePair<byte[], byte[]>> BlockEntries(byte[] block)
    {
        int restarts = (int)BitConverter.ToUInt32(block, block.Length - 4);
        int end = block.Length - 4 - 4 * restarts;
        int pos = 0;
        var key = new byte[0];
        while (pos < end)
        {
            int shared = (int)Varint(block, ref pos);
            int unshared = (int)Varint(block, ref pos);
            int valueLength = (int)Varint(block, ref pos);
            var next = new byte[shared + unshared];
            Buffer.BlockCopy(key, 0, next, 0, shared);
            Buffer.BlockCopy(block, pos, next, shared, unshared);
            pos += unshared;
            key = next;
            yield return new KeyValuePair<byte[], byte[]>(key, Slice(block, pos, valueLength));
            pos += valueLength;
        }
    }

    // Table files hold sorted keys that end in an eight byte sequence and kind tag
    static void FromTable(byte[] data, Newest newest)
    {
        int pos = data.Length - 48;
        Varint(data, ref pos);
        Varint(data, ref pos);
        int indexOffset = (int)Varint(data, ref pos);
        int indexSize = (int)Varint(data, ref pos);
        foreach (var handle in BlockEntries(ReadBlock(data, indexOffset, indexSize)))
        {
            int hp = 0;
            int offset = (int)Varint(handle.Value, ref hp);
            int size = (int)Varint(handle.Value, ref hp);
            foreach (var entry in BlockEntries(ReadBlock(data, offset, size)))
            {
                var key = entry.Key;
                if (key.Length < 8 || !IsLogKey(key, 0, key.Length - 8)) continue;
                ulong tag = BitConverter.ToUInt64(key, key.Length - 8);
                newest.Offer(tag >> 8, (tag & 0xFF) == 1 ? entry.Value : null);
            }
        }
    }

    // Brave keeps its storage files open so they are read with full sharing
    static byte[] ReadShared(string path)
    {
        using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        {
            var buffer = new MemoryStream();
            stream.CopyTo(buffer);
            return buffer.ToArray();
        }
    }

    public static string ReadNewest(string leveldbDir, List<string> warnings)
    {
        var newest = new Newest();
        foreach (var path in Directory.GetFiles(leveldbDir))
        {
            string ext = Path.GetExtension(path).ToLowerInvariant();
            if (ext != ".log" && ext != ".ldb" && ext != ".sst") continue;
            try
            {
                var data = ReadShared(path);
                if (ext == ".log") FromJournal(data, newest);
                else FromTable(data, newest);
            }
            catch (Exception)
            {
                warnings.Add("could not fully read " + Path.GetFileName(path));
            }
        }
        var value = newest.Value;
        if (value == null || value.Length == 0) return null;
        var encoding = value[0] == 0 ? Encoding.Unicode : Encoding.GetEncoding(28591);
        return encoding.GetString(value, 1, value.Length - 1);
    }
}
'@

$leveldb = Join-Path $ProfileDir 'Default\Local Storage\leveldb'
if (-not (Test-Path -LiteralPath $leveldb)) { throw "No kiosk profile storage found at $leveldb" }

$warnings = New-Object 'System.Collections.Generic.List[string]'
$text = [YtKioskAdLog]::ReadNewest($leveldb, $warnings)
foreach ($w in $warnings) { Write-Warning $w }

# Windows PowerShell 5.1 returns a JSON array as one object so it is unrolled here
$entries = @()
if ($text) { $entries = @($text | ConvertFrom-Json | ForEach-Object { $_ }) }
if ($Count -and $entries.Count -gt $Count) { $entries = $entries[($entries.Count - $Count)..($entries.Count - 1)] }

if ($Json) {
    ConvertTo-Json -InputObject $entries -Depth 5
    return
}
if (-not $entries.Count) { 'The log is empty'; return }
foreach ($entry in $entries) {
    $when = $entry.at
    try { $when = [datetimeoffset]::Parse($entry.at).LocalDateTime.ToString('yyyy-MM-dd HH:mm:ss') } catch {}
    $details = $entry.PSObject.Properties | Where-Object { $_.Name -ne 'at' -and $_.Name -ne 'type' } | ForEach-Object {
        $_.Name + '=' + (ConvertTo-Json -InputObject $_.Value -Compress -Depth 5)
    }
    '{0}  {1,-16} {2}' -f $when, $entry.type, ($details -join ' ')
}
