<#
    Media Convert - turns MP3 / MP4 (and other audio or video files) into WAV.
    Uses the Media Foundation decoders that ship with Windows, no extra software.
    Output is saved next to the source file with the same name and a .wav extension.
    Windows PowerShell 5.1.
#>
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Files)

$script:Version = '0.30.0'
$script:Changes = @(
    'Selecting a gap on the timeline no longer changes the controls below: they stay on the last clip, and the gap length shows in the top bar where you can type it or drag the amber edge',
    'Preview now plays the gaps as well as the files, including a gap before the first clip',
    'The main and Edit screens share one bottom row: the blue action button (Convert, Join and convert, or Save clip) then a green Play, which turns red as Stop; Help sits beside Close and Reset moved up',
    'Join all is now called Join and convert',
    'The L and R ticks are centred on their channels, and the output line says when both channels are mixed into one for a mono output',
    'Edit screen: the file and output details now show while joining too, Gap is aligned right, Play sits above Save clip and Loop output is just below Volume',
    'Edit screen: Volume is on the left with Match to selected clip beside it, Play is under the slider and Loop output is below',
    'Save clip also works while joining: it saves the selected clip on its own',
    'Use cases now show their format in brackets, and there are new ones: Standard MP3 (128 kbps), High quality MP3 (320 kbps) and Apple or Windows music and voice (M4A, AAC)',
    'Edit screen: new Save clip button saves the trimmed file as a new numbered file (name (clip 1), name (clip 2)) and tells you it is saved, so one long file can be chopped into several',
    'Edit screen: the help text at the top now shows this file and the output it will make; Help is bottom left beside Reset and Close',
    'Edit screen: Loop output sits left of the volume slider and Play sits under it',
    'Notes appear when an option cannot improve the sound (for example a higher sample rate, stereo from a mono file, or more bits than the original)',
    'New files start unticked; ticking two or more switches the output to One joined file, one or none switches it back to Each file separately',
    'Status now reads Ready for a straight convert, Edited when the file has trims, volume, loops or gaps, Saved after it is converted, and Joined after a join',
    'A cross at the end of each row removes that file from the list',
    'The Edit screen explains that Close keeps your edits for the convert',
    'Main page: tick the files to include, and drag rows by the grip to reorder them',
    'An output choice (each file separately, or one joined file) replaces the Join checkbox',
    'Open folder button removed: click the Complete message, or right-click a row and choose Show in folder',
    'Add files and Edit now sit together on the toolbar',
    'The main screen button is Exit; Settings and Edit say Close',
    'This box closes by itself after 10 seconds; click inside it to keep it open',
    'Pauses are now called gaps',
    'Match to selected clip sits beside the volume slider',
    'The play position only moves when you click the time ruler',
    'ffmpeg detection is stricter: every candidate is actually run, and Settings shows where the working copy is',
    'Loop output now loops the whole joined track, not just the selected clip',
    'Volume slider is finer (1 dB steps, plus or minus 18) and follows the mouse',
    'The joined timeline shows left and right lanes when any clip is stereo',
    'Click or drag on the waveform or the timeline ruler to move the play position, and Play starts from it',
    'Reset now resets every clip on the page (and removes gaps), whatever is selected',
    'Match to selected clip now has a volume icon',
    'New setting: put the Desktop shortcut back when it is missing (off by default)',
    'Installs itself: Desktop and Start menu shortcuts with its own icon',
    'Upgrades the installed copy when you run a newer one, and tells you',
    'Remembers its window position, on any monitor',
    'New Edit layout, volume slider, Match to this clip, gaps at the start and end'
)
$script:IconPlay = ([string][char]0x25B6) + '  Play'
$script:IconStop = ([string][char]0x25A0) + '  Stop'
$script:AppName = 'Media Convert'
$script:RepoUrl = 'https://github.com/MithUK1/media-convert'
$script:DataDir = Join-Path $env:LOCALAPPDATA 'MediaConvert'
$script:ConfigPath = Join-Path $script:DataDir 'config.json'
$script:LogPath = Join-Path $script:DataDir 'MediaConvert.log'
$script:TeamsLimitBytes = 5MB
$script:InputExtensions = @('.mp3', '.mp4', '.wav', '.m4r', '.wma', '.m4a', '.aac', '.mov', '.mkv', '.avi', '.webm', '.flac', '.ogg', '.opus')

# WinForms drag and drop and the file dialogs need a single-threaded apartment, so restart in one if needed.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $relaunch = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $PSCommandPath))
    foreach ($f in $Files) { $relaunch += ('"{0}"' -f $f) }
    Start-Process -FilePath 'powershell.exe' -ArgumentList $relaunch
    return
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# Hides the console this script started in (only when it owns the console) and gives the app its own taskbar identity.
Add-Type -Namespace McWin -Name Native -MemberDefinition (@(
    '[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();',
    '[DllImport("kernel32.dll")] public static extern uint GetConsoleProcessList(uint[] list, uint count);',
    '[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);',
    '[DllImport("shell32.dll")] public static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string id);'
) -join "`n")
[void][McWin.Native]::SetCurrentProcessExplicitAppUserModelID('MithUK1.MediaConvert')
$consoleWindow = [McWin.Native]::GetConsoleWindow()
if ($consoleWindow -ne [IntPtr]::Zero -and [McWin.Native]::GetConsoleProcessList((New-Object 'uint32[]' 4), 4) -le 1) { [void][McWin.Native]::ShowWindow($consoleWindow, 0) }

# ---------------------------------------------------------------------------
# Media Foundation converter (compiled once per run)
# ---------------------------------------------------------------------------

# Builds the C# source for the converter; the 30 IMFAttributes methods are repeated in each interface because COM interop does not inherit them.
function Get-ConverterSource {
    $names = 'GetItem', 'GetItemType', 'CompareItem', 'Compare', 'GetUINT32', 'GetUINT64', 'GetDouble', 'GetGUID', 'GetStringLength', 'GetString',
        'GetAllocatedString', 'GetBlobSize', 'GetBlob', 'GetAllocatedBlob', 'GetUnknown', 'SetItem', 'DeleteItem', 'DeleteAllItems', 'SetUINT32',
        'SetUINT64', 'SetDouble', 'SetGUID', 'SetString', 'SetBlob', 'SetUnknown', 'LockStore', 'UnlockStore', 'GetCount', 'GetItemByIndex', 'CopyAllItems'
    $lines = foreach ($n in $names) {
        switch ($n) {
            'SetUINT32' { '[PreserveSig] int SetUINT32(ref Guid key, int value);' }
            'GetUINT32' { '[PreserveSig] int GetUINT32(ref Guid key, out int value);' }
            'GetGUID' { '[PreserveSig] int GetGUID(ref Guid key, out Guid value);' }
            'SetGUID' { '[PreserveSig] int SetGUID(ref Guid key, ref Guid value);' }
            default { '[PreserveSig] int ' + $n + '();' }
        }
    }
    $attrs = $lines -join "`n"

    $src = @'
using System;
using System.IO;
using System.Runtime.InteropServices;

namespace MediaConvert
{
    [ComImport, Guid("44AE0FA8-EA31-4109-8D2E-4CAE4997C555"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMFMediaType
    {
        @@ATTRS@@
    }

    [ComImport, Guid("045FA593-8799-42B8-BC8D-8968C6453507"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMFMediaBuffer
    {
        [PreserveSig] int Lock(out IntPtr buffer, out int maxLength, out int currentLength);
        [PreserveSig] int Unlock();
        [PreserveSig] int GetCurrentLength(out int length);
        [PreserveSig] int SetCurrentLength(int length);
        [PreserveSig] int GetMaxLength(out int length);
    }

    [ComImport, Guid("C40A00F2-B93A-4D80-AE8C-5A1C634F58E4"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMFSample
    {
        @@ATTRS@@
        [PreserveSig] int GetSampleFlags(out uint flags);
        [PreserveSig] int SetSampleFlags(uint flags);
        [PreserveSig] int GetSampleTime(out long time);
        [PreserveSig] int SetSampleTime(long time);
        [PreserveSig] int GetSampleDuration(out long duration);
        [PreserveSig] int SetSampleDuration(long duration);
        [PreserveSig] int GetBufferCount(out uint count);
        [PreserveSig] int GetBufferByIndex(uint index, out IMFMediaBuffer buffer);
        [PreserveSig] int ConvertToContiguousBuffer(out IMFMediaBuffer buffer);
    }

    [ComImport, Guid("70AE66F2-C809-4E4F-8915-BDCB406B7993"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMFSourceReader
    {
        [PreserveSig] int GetStreamSelection(uint stream, out int selected);
        [PreserveSig] int SetStreamSelection(uint stream, int selected);
        [PreserveSig] int GetNativeMediaType(uint stream, uint index, out IMFMediaType type);
        [PreserveSig] int GetCurrentMediaType(uint stream, out IMFMediaType type);
        [PreserveSig] int SetCurrentMediaType(uint stream, IntPtr reserved, IMFMediaType type);
        [PreserveSig] int SetCurrentPosition(ref Guid format, IntPtr position);
        [PreserveSig] int ReadSample(uint stream, uint flags, out uint actualStream, out uint streamFlags, out long timestamp, out IMFSample sample);
        [PreserveSig] int Flush(uint stream);
        [PreserveSig] int GetServiceForStream(uint stream, ref Guid service, ref Guid iid, out IntPtr obj);
        [PreserveSig] int GetPresentationAttribute(uint stream, ref Guid key, IntPtr value);
    }

    public static class Converter
    {
        [DllImport("mfplat.dll")] static extern int MFStartup(uint version, uint flags);
        [DllImport("mfplat.dll")] static extern int MFShutdown();
        [DllImport("mfplat.dll")] static extern int MFCreateMediaType(out IMFMediaType type);
        [DllImport("mfreadwrite.dll", CharSet = CharSet.Unicode)]
        static extern int MFCreateSourceReaderFromURL(string url, IntPtr attributes, out IMFSourceReader reader);

        const uint ALL = 0xFFFFFFFE, AUDIO = 0xFFFFFFFD, SOURCE = 0xFFFFFFFF;
        static readonly Guid mfMajor = new Guid("48eba18e-f8c9-4687-bf11-0a74c9f96a8f");
        static readonly Guid mfSub = new Guid("f7e34c9a-42e8-4714-b74b-cb29d72c35e5");
        static readonly Guid mfChannels = new Guid("37e48bf5-645e-4c5b-89de-ada9e29b696a");
        static readonly Guid mfRate = new Guid("5faeeae7-0290-4c31-9e8a-c534f68d9dba");
        static readonly Guid mfBits = new Guid("f2deb57f-40fa-4764-aa33-ed4f2d1ff669");
        static readonly Guid mfAlign = new Guid("322de230-9eeb-43bd-ab7a-ff412251541d");
        static readonly Guid mfBytes = new Guid("1aab75c8-cfef-451c-ab95-ac034b8e1731");
        static readonly Guid mfIndep = new Guid("c9173739-5e56-461c-b713-46fb995cb95f");
        static readonly Guid mfDuration = new Guid("6c990d33-bb8e-477a-8598-0d5d577e0ceb");
        static readonly Guid typeAudio = new Guid("73647561-0000-0010-8000-00AA00389B71");
        static readonly Guid typePcm = new Guid("00000001-0000-0010-8000-00AA00389B71");

        static void Check(int hr, string what)
        {
            if (hr < 0) throw new InvalidOperationException(what + " (0x" + hr.ToString("X8") + ")");
        }

        // Reads the length in seconds from the open reader, or 0 when the file does not say.
        static double ReadDuration(IMFSourceReader reader)
        {
            double seconds = 0;
            Guid key = mfDuration;
            IntPtr pv = Marshal.AllocCoTaskMem(24);
            for (int i = 0; i < 24; i++) Marshal.WriteByte(pv, i, 0);
            if (reader.GetPresentationAttribute(SOURCE, ref key, pv) >= 0 && Marshal.ReadInt16(pv) == 21)
                seconds = Marshal.ReadInt64(pv, 8) / 10000000.0;
            Marshal.FreeCoTaskMem(pv);
            return seconds;
        }

        // Opens a file and asks Windows for its first audio track as PCM in the given format.
        static IMFSourceReader Open(string src, int rate, int channels, int bits, out double seconds)
        {
            IMFSourceReader reader;
            Check(MFCreateSourceReaderFromURL(src, IntPtr.Zero, out reader), "This file could not be opened");
            Check(reader.SetStreamSelection(ALL, 0), "Stream selection failed");
            if (reader.SetStreamSelection(AUDIO, 1) < 0) throw new InvalidOperationException("No audio track found in this file");
            IMFMediaType type;
            Check(MFCreateMediaType(out type), "Could not create the output format");
            int align = channels * bits / 8;
            Guid k;
            k = mfMajor; Guid a = typeAudio; Check(type.SetGUID(ref k, ref a), "format");
            k = mfSub; Guid p = typePcm; Check(type.SetGUID(ref k, ref p), "format");
            k = mfChannels; Check(type.SetUINT32(ref k, channels), "format");
            k = mfRate; Check(type.SetUINT32(ref k, rate), "format");
            k = mfBits; Check(type.SetUINT32(ref k, bits), "format");
            k = mfAlign; Check(type.SetUINT32(ref k, align), "format");
            k = mfBytes; Check(type.SetUINT32(ref k, align * rate), "format");
            k = mfIndep; Check(type.SetUINT32(ref k, 1), "format");
            Check(reader.SetCurrentMediaType(AUDIO, IntPtr.Zero, type), "Windows cannot decode the audio in this file");
            seconds = ReadDuration(reader);
            return reader;
        }

        // Copies the part of an audio stream between start and end (seconds, end 0 = to the end) to dst. pick 1 or 2 keeps only the left or right channel of a stereo decode, written as outCh channels. Returns bytes written.
        static long Decode(IMFSourceReader reader, Stream dst, int rate, int decodeCh, int bits, double start, double end, int pick, int outCh, double seconds, Action<double> progress)
        {
            int bytes = bits / 8;
            int frame = decodeCh * bytes;
            long startByte = start > 0 ? (long)(start * rate) * frame : 0;
            long endByte = end > 0 ? (long)(end * rate) * frame : long.MaxValue;
            long pos = 0, written = 0;
            byte[] chunk = new byte[65520];
            byte[] outBuf = new byte[65520 * 2];
            while (pos < endByte)
            {
                uint actual, flags; long stamp; IMFSample sample;
                Check(reader.ReadSample(AUDIO, 0, out actual, out flags, out stamp, out sample), "Reading the audio failed");
                if ((flags & 2) != 0) break;
                if (sample == null) continue;
                IMFMediaBuffer buffer;
                Check(sample.ConvertToContiguousBuffer(out buffer), "Reading the audio failed");
                IntPtr data; int max, len;
                Check(buffer.Lock(out data, out max, out len), "Reading the audio failed");
                int from = (int)Math.Max(0, startByte - pos);
                int to = (int)Math.Min((long)len, endByte - pos);
                int offset = from;
                while (offset < to)
                {
                    int n = Math.Min(chunk.Length, to - offset);
                    Marshal.Copy(new IntPtr(data.ToInt64() + offset), chunk, 0, n);
                    if (pick == 0)
                    {
                        dst.Write(chunk, 0, n);
                        written += n;
                    }
                    else
                    {
                        int frames = n / (2 * bytes);
                        int o = 0;
                        for (int f = 0; f < frames; f++)
                        {
                            int s = f * 2 * bytes + (pick - 1) * bytes;
                            for (int c = 0; c < outCh; c++) { Buffer.BlockCopy(chunk, s, outBuf, o, bytes); o += bytes; }
                        }
                        dst.Write(outBuf, 0, o);
                        written += o;
                    }
                    offset += n;
                }
                buffer.Unlock();
                pos += len;
                Marshal.ReleaseComObject(buffer);
                Marshal.ReleaseComObject(sample);
                if (progress != null && seconds > 0) progress(Math.Min(1.0, stamp / (seconds * 10000000.0)));
            }
            return written;
        }

        // Reads the first audio track's format without converting: returns codec|rate|channels|bits|bytesPerSecond|seconds.
        public static string Probe(string src)
        {
            Guid sk = mfSub, ck = mfChannels, rk = mfRate, bk = mfBits, yk = mfBytes;
            Check(MFStartup(0x20070, 0), "Media Foundation could not start");
            try
            {
                IMFSourceReader reader;
                Check(MFCreateSourceReaderFromURL(src, IntPtr.Zero, out reader), "open");
                IMFMediaType type;
                Check(reader.GetNativeMediaType(AUDIO, 0, out type), "no audio");
                Guid sub; int ch = 0, rate = 0, bits = 0, bps = 0;
                type.GetGUID(ref sk, out sub);
                type.GetUINT32(ref ck, out ch);
                type.GetUINT32(ref rk, out rate);
                type.GetUINT32(ref bk, out bits);
                type.GetUINT32(ref yk, out bps);
                string codec;
                int tag = BitConverter.ToInt32(sub.ToByteArray(), 0);
                switch (tag)
                {
                    case 1: codec = "PCM"; break;
                    case 3: codec = "PCM float"; break;
                    case 0x55: codec = "MP3"; break;
                    case 0x1610: case 0xFF: codec = "AAC"; break;
                    case 0x160: case 0x161: codec = "WMA"; break;
                    case 0x162: codec = "WMA Pro"; break;
                    case 0xF1AC: codec = "FLAC"; break;
                    case 0x704F: codec = "Opus"; break;
                    default: codec = "Audio"; break;
                }
                double seconds = ReadDuration(reader);
                Marshal.ReleaseComObject(reader);
                return codec + "|" + rate + "|" + ch + "|" + bits + "|" + bps + "|" + seconds.ToString(System.Globalization.CultureInfo.InvariantCulture);
            }
            finally { MFShutdown(); }
        }

        // Decodes src to WAV at the requested format, keeping only start..end seconds (end 0 = to the end). pick 0 keeps the channels as asked, 1 or 2 keeps one source channel of a stereo track. Returns the length in seconds.
        public static double ToWav(string src, string dst, int rate, int channels, int bits, double start, double end, int pick, Action<double> progress)
        {
            Check(MFStartup(0x20070, 0), "Media Foundation could not start");
            try
            {
                double seconds;
                int decodeCh = pick == 0 ? channels : 2;
                IMFSourceReader reader = Open(src, rate, decodeCh, bits, out seconds);
                long written;
                int align = channels * bits / 8;
                using (FileStream fs = new FileStream(dst, FileMode.Create, FileAccess.Write))
                {
                    fs.Write(new byte[44], 0, 44);
                    written = Decode(reader, fs, rate, decodeCh, bits, start, end, pick, channels, seconds, progress);
                    if (written == 0) throw new InvalidOperationException("The file has no audio to convert");
                    WriteHeader(fs, written, channels, rate, bits);
                }
                Marshal.ReleaseComObject(reader);
                return (double)written / (align * rate);
            }
            finally
            {
                MFShutdown();
            }
        }

        // Writes the 44-byte WAV header at the start of the stream once the data length is known.
        static void WriteHeader(FileStream fs, long written, int channels, int rate, int bits)
        {
            int align = channels * bits / 8;
            fs.Seek(0, SeekOrigin.Begin);
            BinaryWriter w = new BinaryWriter(fs);
            w.Write(new char[] { 'R', 'I', 'F', 'F' });
            w.Write((int)(36 + written));
            w.Write(new char[] { 'W', 'A', 'V', 'E', 'f', 'm', 't', ' ' });
            w.Write(16);
            w.Write((short)1);
            w.Write((short)channels);
            w.Write(rate);
            w.Write(align * rate);
            w.Write((short)align);
            w.Write((short)bits);
            w.Write(new char[] { 'd', 'a', 't', 'a' });
            w.Write((int)written);
            w.Flush();
        }

        // Reads min and max sample values for each of `columns` slices of the file, per channel (at most 2), for drawing a waveform. Layout: channel, column, min then max.
        public static float[] Peaks(string src, int columns, out int channels, out double seconds)
        {
            string[] info = Probe(src).Split('|');
            channels = Math.Max(1, Math.Min(2, int.Parse(info[2])));
            Check(MFStartup(0x20070, 0), "Media Foundation could not start");
            try
            {
                double dur;
                IMFSourceReader reader = Open(src, 8000, channels, 16, out dur);
                MemoryStream ms = new MemoryStream();
                Decode(reader, ms, 8000, channels, 16, 0, 0, 0, channels, dur, null);
                Marshal.ReleaseComObject(reader);
                byte[] buf = ms.GetBuffer();
                long frames = ms.Length / (2 * channels);
                seconds = frames / 8000.0;
                float[] res = new float[channels * columns * 2];
                for (int c = 0; c < channels; c++)
                    for (int col = 0; col < columns; col++)
                    {
                        long s0 = col * frames / columns, s1 = (col + 1) * frames / columns;
                        short mn = 0, mx = 0;
                        for (long s = s0; s < s1; s++)
                        {
                            short v = BitConverter.ToInt16(buf, (int)((s * channels + c) * 2));
                            if (v < mn) mn = v;
                            if (v > mx) mx = v;
                        }
                        res[(c * columns + col) * 2] = mn / 32768f;
                        res[(c * columns + col) * 2 + 1] = mx / 32768f;
                    }
                return res;
            }
            finally { MFShutdown(); }
        }

        // Changes the loudness of a 16 or 24-bit PCM WAV in place: normalize raises the loudest peak to about -1 dB, otherwise db is added (negative lowers).
        public static void ApplyGain(string path, double db, bool normalize)
        {
            byte[] b = File.ReadAllBytes(path);
            int pos = 12, bits = 16, at = -1, len = 0;
            while (pos + 8 <= b.Length)
            {
                string id = System.Text.Encoding.ASCII.GetString(b, pos, 4);
                int size = BitConverter.ToInt32(b, pos + 4);
                if (id == "fmt ") bits = BitConverter.ToInt16(b, pos + 8 + 14);
                if (id == "data") { at = pos + 8; len = Math.Min(size, b.Length - at); break; }
                pos += 8 + size + (size & 1);
            }
            if (at < 0 || (bits != 16 && bits != 24)) return;
            int step = bits / 8;
            double max = bits == 16 ? 32768.0 : 8388608.0;
            double gain = Math.Pow(10.0, db / 20.0);
            if (normalize)
            {
                double peak = 0;
                for (int i = at; i + step <= at + len; i += step)
                    peak = Math.Max(peak, Math.Abs(Sample(b, i, bits)));
                if (peak <= 0) return;
                gain = 0.891 * max / peak;
            }
            if (Math.Abs(gain - 1.0) < 0.0005) return;
            for (int i = at; i + step <= at + len; i += step)
            {
                double v = Math.Round(Sample(b, i, bits) * gain);
                v = Math.Max(-max, Math.Min(max - 1, v));
                int iv = (int)v;
                b[i] = (byte)(iv & 0xFF); b[i + 1] = (byte)((iv >> 8) & 0xFF);
                if (bits == 24) b[i + 2] = (byte)((iv >> 16) & 0xFF);
            }
            File.WriteAllBytes(path, b);
        }

        static int Sample(byte[] b, int i, int bits)
        {
            if (bits == 16) return (short)(b[i] | (b[i + 1] << 8));
            return ((b[i + 2] << 24) | (b[i + 1] << 16) | (b[i] << 8)) >> 8;
        }
        // Joins WAV files that share one format into a single WAV, in the order given.
        public static void JoinWavs(string[] files, string dst)
        {
            int ch = 0, rate = 0, bits = 0;
            long total = 0;
            using (FileStream o = new FileStream(dst, FileMode.Create, FileAccess.Write))
            {
                o.Write(new byte[44], 0, 44);
                foreach (string f in files)
                {
                    using (FileStream fs = new FileStream(f, FileMode.Open, FileAccess.Read))
                    {
                        BinaryReader br = new BinaryReader(fs);
                        br.ReadBytes(12);
                        int fch = 0, frate = 0, fbits = 0;
                        while (fs.Position + 8 <= fs.Length)
                        {
                            string id = new string(br.ReadChars(4));
                            int size = br.ReadInt32();
                            if (id == "fmt ")
                            {
                                br.ReadInt16(); fch = br.ReadInt16(); frate = br.ReadInt32(); br.ReadInt32(); br.ReadInt16(); fbits = br.ReadInt16();
                                fs.Seek(size - 16 + (size & 1), SeekOrigin.Current);
                            }
                            else if (id == "data")
                            {
                                if (ch == 0) { ch = fch; rate = frate; bits = fbits; }
                                else if (ch != fch || rate != frate || bits != fbits) throw new InvalidOperationException("The files could not be matched to one format");
                                long left = size > 0 && size < fs.Length ? size : fs.Length - fs.Position;
                                byte[] b = new byte[65536];
                                while (left > 0)
                                {
                                    int n = fs.Read(b, 0, (int)Math.Min(b.Length, left));
                                    if (n <= 0) break;
                                    o.Write(b, 0, n);
                                    left -= n; total += n;
                                }
                                break;
                            }
                            else fs.Seek(size + (size & 1), SeekOrigin.Current);
                        }
                    }
                }
                if (total == 0) throw new InvalidOperationException("The files have no audio to join");
                WriteHeader(o, total, ch, rate, bits);
            }
        }
    }
}
'@
    return $src.Replace('@@ATTRS@@', $attrs)
}

# ---------------------------------------------------------------------------
# Use cases, options and settings
# ---------------------------------------------------------------------------

$script:Targets = @('WAV', 'MP3', 'MP4', 'M4A', 'M4R', 'WMA', 'FLAC', 'OGG', 'AAC', 'AIFF', 'OPUS')
$script:Lossless = @('WAV', 'FLAC', 'AIFF')
$script:Updating = $false
$script:Busy = $false
$script:Outputs = @{}
$script:Details = @{}
$script:Edits = @{}
$script:WaveCache = @{}
$script:SilenceCount = 0
$script:StripRects = @()
$script:EditPath = ''
$script:GapPath = ''
$script:EditUpdating = $false
$script:Wave = $null
$script:Player = $null
$script:PlayWatch = $null
$script:PlayLength = 0.0
$script:PlayBase = 0.0
$script:Cue = 0.0
$script:CueDrag = $null
$script:JoinRepeat = 1
$script:PlayPass = 0.0
$script:Ffmpeg = $null
$script:UseCaseId = 'phone'
$script:Target = 'WAV'

# Builds one use case: the output type and options chosen when it is picked. Ch 0 and Rate 0 mean "same as original".
function New-UseCase {
    param([string]$Id, [string]$Name, [string]$Target, [string]$Enc, [int]$Ch, [int]$Rate, [int]$Kbps, [string]$Hint)
    [pscustomobject]@{ Id = $Id; Name = $Name; Target = $Target; Enc = $Enc; Ch = $Ch; Rate = $Rate; Kbps = $Kbps; Hint = $Hint }
}

# The list of ready-made use cases; the first is the default.
function Get-UseCases {
    @(
        (New-UseCase 'phone' 'Phone system or Teams greeting (8 kHz mono WAV)' 'WAV' 'pcm16' 1 8000 0 'Teams auto attendant and call queue greetings, and desk phone ringtones. Teams takes uncompressed PCM WAV up to 5 MB.'),
        (New-UseCase 'teams16' 'Teams greeting, clearer speech (16 kHz mono WAV)' 'WAV' 'pcm16' 1 16000 0 'Same as the phone setting with better voice quality, for greetings that are mostly speech.'),
        (New-UseCase 'voip' 'VoIP or PBX system (G.711 u-law, 8 kHz)' 'WAV' 'mulaw' 1 8000 0 'Hold music and prompts for Asterisk, 3CX and similar phone systems. Not for Teams, which needs PCM.'),
        (New-UseCase 'iphone' 'iPhone ringtone (M4R, AAC, up to 40 s)' 'M4R' 'aac' 2 44100 128 'iPhone ringtones. iOS only plays ringtones up to 40 seconds.'),
        (New-UseCase 'android' 'Android ringtone or alert (MP3, 128 kbps)' 'MP3' 'mp3' 2 44100 128 'Ringtones, alarms and notification sounds on Android and most other devices.'),
        (New-UseCase 'speech' 'Speech recognition (16 kHz mono WAV)' 'WAV' 'pcm16' 1 16000 0 'The 16 kHz mono 16-bit WAV that most speech-to-text tools expect.'),
        (New-UseCase 'podcast' 'Podcast or voice recording (MP3, 64 kbps mono)' 'MP3' 'mp3' 1 44100 64 'Spoken word that stays small. 64 kbps mono sounds clear for voice.'),
        (New-UseCase 'musicsmall' 'Music for a phone or player (MP3, 192 kbps)' 'MP3' 'mp3' 2 44100 192 'Good-sounding music at a modest size that plays everywhere.'),
        (New-UseCase 'mp3std' 'Standard MP3 (128 kbps stereo)' 'MP3' 'mp3' 2 44100 128 'The usual size for downloaded music and general sharing. Plays everywhere.'),
        (New-UseCase 'mp3hq' 'High quality MP3 (320 kbps stereo)' 'MP3' 'mp3' 2 44100 320 'The best an MP3 can sound, about 2.4 MB per minute. Plays everywhere.'),
        (New-UseCase 'm4a' 'Apple or Windows music and voice (M4A, AAC 128 kbps)' 'M4A' 'aac' 2 44100 128 'The AAC format used by iTunes, Apple Music and the Windows Voice Recorder: smaller than MP3 at the same quality.'),
        (New-UseCase 'lossless' 'Music archive (FLAC, 16-bit 44.1 kHz)' 'FLAC' 'pcm16' 2 44100 0 'CD-quality music with no loss, about half the size of WAV.'),
        (New-UseCase 'cd' 'CD quality (WAV, 16-bit 44.1 kHz stereo)' 'WAV' 'pcm16' 2 44100 0 'Standard uncompressed CD audio for burning or editing.'),
        (New-UseCase 'video' 'Video or studio work (WAV, 24-bit 48 kHz)' 'WAV' 'pcm24' 2 48000 0 'Uncompressed 24-bit 48 kHz, the usual format for video editors and audio software.'),
        (New-UseCase 'web' 'Web or streaming (Opus, 96 kbps)' 'OPUS' 'opus' 2 48000 96 'Small, high-quality audio for websites and apps. Plays in modern browsers.'),
        (New-UseCase 'custom' 'Custom' 'WAV' 'pcm16' 0 0 128 'Your own settings. Change any option and the use case becomes Custom.')
    )
}

# Returns the use case with the given id.
function Get-UseCase {
    param([string]$Id)
    foreach ($u in (Get-UseCases)) { if ($u.Id -eq $Id) { return $u } }
    return (Get-UseCases)[0]
}

# The encodings offered for each lossless output type.
function Get-EncodingOptions {
    param([string]$Target)
    switch ($Target) {
        'WAV' { return @(@('pcm16', '16-bit PCM'), @('pcm8', '8-bit PCM'), @('pcm24', '24-bit PCM'), @('pcm32', '32-bit PCM'), @('f32', '32-bit float'), @('alaw', 'A-law (G.711)'), @('mulaw', 'u-law (G.711)')) }
        'FLAC' { return @(@('pcm16', '16-bit'), @('pcm24', '24-bit')) }
        'AIFF' { return @(@('pcm16', '16-bit PCM'), @('pcm8', '8-bit PCM'), @('pcm24', '24-bit PCM')) }
    }
}

# The bitrates offered for lossy output types.
function Get-KbpsOptions { @(32, 48, 64, 96, 128, 160, 192, 256, 320) }

# The sample rates a target can write; 0 is "same as original".
function Get-RateOptions {
    param([string]$Target)
    $all = @(0, 8000, 11025, 16000, 22050, 24000, 32000, 44100, 48000, 96000)
    switch ($Target) {
        'OPUS' { return @(0, 8000, 16000, 24000, 48000) }
        'MP3' { return @($all | Where-Object { $_ -ne 96000 }) }
        'WMA' { return @($all | Where-Object { $_ -ne 96000 -and $_ -ne 24000 }) }
        default { return $all }
    }
}

# Names a sample rate for the list.
function Get-RateName {
    param([int]$Rate)
    if ($Rate -eq 0) { return 'Same as original' }
    return ('{0:0.###} kHz' -f ($Rate / 1000))
}

# Names a channel choice for the list.
function Get-ChannelName {
    param([int]$Ch)
    switch ($Ch) { 0 { 'Same as original' } 1 { 'Mono' } default { 'Stereo' } }
}

# Returns the default settings.
function Get-DefaultConfig {
    @{
        RememberLast = $true; DefaultUseCase = 'phone'
        LastUseCase = 'phone'; LastTarget = 'WAV'; LastEnc = 'pcm16'; LastCh = 1; LastRate = 8000; LastKbps = 128
        IfExists = 'Ask'; OutputFolder = ''; CloseEnabled = $false; CloseSeconds = 5; RestoreShortcut = $false; WindowX = -1; WindowY = -1
    }
}

# Adds a line to the log file and keeps it to the last 500 lines so it never grows.
function Write-Log {
    param([string]$Text)
    try {
        if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }
        Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Text)
        $all = @(Get-Content -LiteralPath $script:LogPath)
        if ($all.Count -gt 500) { Set-Content -LiteralPath $script:LogPath -Value ($all | Select-Object -Last 500) }
    } catch { }
}

# Reads the settings file and fills any missing or unreadable value from the defaults, so a bad edit never stops the app starting.
function Import-Config {
    $cfg = Get-DefaultConfig
    if (Test-Path -LiteralPath $script:ConfigPath) {
        try {
            $raw = Get-Content -LiteralPath $script:ConfigPath -Raw | ConvertFrom-Json
            foreach ($key in @($cfg.Keys)) {
                if ($null -ne $raw.$key) { $cfg[$key] = $raw.$key }
            }
        } catch {
            Write-Log ('Settings file could not be read, defaults used: ' + $_.Exception.Message)
        }
    }
    $ids = @((Get-UseCases).Id)
    if ($ids -notcontains $cfg.DefaultUseCase -or $cfg.DefaultUseCase -eq 'custom') { $cfg.DefaultUseCase = 'phone' }
    if ($ids -notcontains $cfg.LastUseCase) { $cfg.LastUseCase = 'phone' }
    if ($script:Targets -notcontains $cfg.LastTarget) { $cfg.LastTarget = 'WAV' }
    if (@('Ask', 'Replace', 'KeepBoth') -notcontains $cfg.IfExists) { $cfg.IfExists = 'Ask' }
    $cfg.OutputFolder = [string]$cfg.OutputFolder
    $cfg.RememberLast = [bool]$cfg.RememberLast
    $cfg.CloseEnabled = [bool]$cfg.CloseEnabled
    $cfg.RestoreShortcut = [bool]$cfg.RestoreShortcut
    $cfg.CloseSeconds = [math]::Max(1, [math]::Min(60, [int]$cfg.CloseSeconds))
    $cfg.LastCh = [int]$cfg.LastCh; $cfg.LastRate = [int]$cfg.LastRate; $cfg.LastKbps = [int]$cfg.LastKbps
    return $cfg
}

# Writes the settings to a temporary file, checks it reads back, then swaps it in.
function Save-Config {
    try {
        if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }
        $tmp = $script:ConfigPath + '.tmp'
        $script:Config | ConvertTo-Json | Set-Content -LiteralPath $tmp -Encoding UTF8
        $null = Get-Content -LiteralPath $tmp -Raw | ConvertFrom-Json
        Move-Item -LiteralPath $tmp -Destination $script:ConfigPath -Force
    } catch {
        Write-Log ('Settings could not be saved: ' + $_.Exception.Message)
    }
}

# ---------------------------------------------------------------------------
# ffmpeg (optional helper for every output type except plain PCM WAV, and for unusual input files)
# ---------------------------------------------------------------------------

# Looks for ffmpeg on this PC (refreshing PATH first so a fresh install is seen) and returns its path and version, or $null.
function Get-FfmpegInfo {
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    # candidates in order of preference: the winget install the app makes, then anything else on PATH
    $cands = @()
    $links = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\ffmpeg.exe'
    if (Test-Path -LiteralPath $links) { $cands += [pscustomobject]@{ Path = $links; Source = 'winget' } }
    $pkgs = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Path -LiteralPath $pkgs) {
        foreach ($dir in (Get-ChildItem -LiteralPath $pkgs -Directory -Filter 'Gyan.FFmpeg*' -ErrorAction SilentlyContinue)) {
            $hit = Get-ChildItem -LiteralPath $dir.FullName -Filter ffmpeg.exe -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($hit) { $cands += [pscustomobject]@{ Path = $hit.FullName; Source = 'winget' } }
        }
    }
    foreach ($c in @(Get-Command ffmpeg.exe -All -ErrorAction SilentlyContinue)) { $cands += [pscustomobject]@{ Path = $c.Source; Source = 'PATH' } }
    foreach ($c in $cands) {
        # a candidate only counts when it really runs and reports itself as ffmpeg
        try {
            $psi = New-Object Diagnostics.ProcessStartInfo
            $psi.FileName = $c.Path; $psi.Arguments = '-version'; $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
            $p = [Diagnostics.Process]::Start($psi)
            $out = $p.StandardOutput.ReadLine()
            if (-not $p.WaitForExit(8000)) { try { $p.Kill() } catch { }; continue }
            if ($p.ExitCode -ne 0 -or $out -notmatch '^ffmpeg version\s+(\S+)') { continue }
            $parts = $Matches[1] -split '-'
            $version = $(if ($parts[0] -match '^\d') { $parts[0] } else { ($parts | Select-Object -First 2) -join '-' })
            return [pscustomobject]@{ Path = $c.Path; Version = $version; Source = $c.Source }
        } catch { }
    }
    return $null
}
# Builds the ffmpeg options for the chosen output type and settings.
function Get-FfmpegOptions {
    param($Opt, [int]$Pick = 0)
    $o = @()
    if ($Pick -gt 0) {
        $n = $Pick - 1
        if ($Opt.Ch -eq 2) { $o += '-af', ('pan=stereo|c0=c{0}|c1=c{0}' -f $n) } else { $o += '-af', ('pan=mono|c0=c{0}' -f $n) }
    } elseif ($Opt.Ch -gt 0) { $o += '-ac', [string]$Opt.Ch }
    if ($Opt.Rate -gt 0) { $o += '-ar', [string]$Opt.Rate }
    $rate = '{0}k' -f $Opt.Kbps
    switch ($Opt.Target) {
        'WAV' {
            $codec = @{ pcm16 = 'pcm_s16le'; pcm8 = 'pcm_u8'; pcm24 = 'pcm_s24le'; pcm32 = 'pcm_s32le'; f32 = 'pcm_f32le'; alaw = 'pcm_alaw'; mulaw = 'pcm_mulaw' }[$Opt.Enc]
            $o += '-c:a', $codec, '-f', 'wav'
        }
        'FLAC' {
            if ($Opt.Enc -eq 'pcm24') { $o += '-sample_fmt', 's32', '-bits_per_raw_sample', '24' } else { $o += '-sample_fmt', 's16' }
            $o += '-c:a', 'flac', '-f', 'flac'
        }
        'AIFF' {
            $codec = @{ pcm16 = 'pcm_s16be'; pcm8 = 'pcm_s8'; pcm24 = 'pcm_s24be' }[$Opt.Enc]
            $o += '-c:a', $codec, '-f', 'aiff'
        }
        'MP3' { $o += '-c:a', 'libmp3lame', '-b:a', $rate, '-f', 'mp3' }
        'MP4' { $o += '-c:a', 'aac', '-b:a', $rate, '-f', 'mp4' }
        'M4A' { $o += '-c:a', 'aac', '-b:a', $rate, '-f', 'ipod' }
        'M4R' { $o += '-c:a', 'aac', '-b:a', $rate, '-f', 'ipod' }
        'WMA' { $o += '-c:a', 'wmav2', '-b:a', $rate, '-f', 'asf' }
        'OGG' { $o += '-c:a', 'libvorbis', '-b:a', $rate, '-f', 'ogg' }
        'AAC' { $o += '-c:a', 'aac', '-b:a', $rate, '-f', 'adts' }
        'OPUS' { $o += '-c:a', 'libopus', '-b:a', $rate, '-f', 'opus' }
    }
    return $o
}

# Runs ffmpeg on one file while keeping the window responsive; throws with ffmpeg's last message on failure.
function Invoke-Ffmpeg {
    param([string]$Source, [string]$Dest, [string[]]$Options, [double]$Start = 0, [double]$End = 0)
    $trim = @()
    $inv = [Globalization.CultureInfo]::InvariantCulture
    if ($Start -gt 0) { $trim += '-ss', $Start.ToString('0.###', $inv) }
    if ($End -gt 0) { $trim += '-to', $End.ToString('0.###', $inv) }
    $parts = @('-hide_banner', '-nostdin', '-loglevel', 'error', '-y', '-i', ('"{0}"' -f $Source)) + $trim + @('-map', '0:a:0', '-vn') + $Options + @(('"{0}"' -f $Dest))
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $script:Ffmpeg.Path
    $psi.Arguments = $parts -join ' '
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.RedirectStandardError = $true
    $p = [Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    $script:Progress.Style = 'Marquee'
    while (-not $p.HasExited) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 40 }
    $p.WaitForExit()
    $script:Progress.Style = 'Continuous'
    if ($p.ExitCode -ne 0) {
        $last = ($errTask.Result -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)
        throw ('ffmpeg could not convert this file: ' + $last)
    }
}

# Marks the list items that cannot run without ffmpeg so they show greyed out and cannot be chosen.
function Update-DisabledFlags {
    $no = -not $script:Ffmpeg
    $pcm = @('pcm8', 'pcm16', 'pcm24', 'pcm32')
    $script:UseCaseCombo.Tag.Disabled = @((Get-UseCases) | ForEach-Object { $no -and $_.Id -ne 'custom' -and ($_.Target -ne 'WAV' -or $pcm -notcontains $_.Enc) })
    $script:TargetCombo.Tag.Disabled = @($script:Targets | ForEach-Object { $no -and $_ -ne 'WAV' })
    if ($script:Lossless -contains $script:Target) {
        $script:EncCombo.Tag.Disabled = @(Get-EncodingOptions $script:Target | ForEach-Object { $no -and ($script:Target -ne 'WAV' -or $pcm -notcontains $_[0]) })
    } else {
        $script:EncCombo.Tag.Disabled = @(Get-KbpsOptions | ForEach-Object { $no })
    }
    foreach ($c in $script:UseCaseCombo, $script:TargetCombo, $script:EncCombo) { $c.Invalidate() }
}

# Refreshes the ffmpeg line and Install button on the Settings screen.
function Update-FfmpegStatus {
    $script:Ffmpeg = Get-FfmpegInfo
    Update-DisabledFlags
    if ($script:Ffmpeg) {
        $v = $(if ($script:Ffmpeg.Version) { ' version ' + $script:Ffmpeg.Version } else { '' })
        $script:FfmpegStatus.Text = ('Installed' + $v + ' - ' + $script:Ffmpeg.Path)
        $script:FfmpegStatus.AutoEllipsis = $true
        $script:FfmpegStatus.ForeColor = $script:Green
        $script:InstallButton.Visible = $false
    } else {
        $script:FfmpegStatus.Text = 'Not installed'
        $script:FfmpegStatus.ForeColor = $script:Amber
        $script:InstallButton.Visible = $true
        $script:InstallButton.Enabled = [bool](Get-Command winget.exe -ErrorAction SilentlyContinue)
        $script:InstallButton.Text = 'Install ffmpeg'
        if (-not $script:InstallButton.Enabled) { $script:FfmpegStatus.Text = 'Not installed, and winget was not found' }
    }
}

# ---------------------------------------------------------------------------
# Options on the main screen
# ---------------------------------------------------------------------------

# Reads the three option lists and the output type into one object.
function Get-CurrentOptions {
    $lossless = $script:Lossless -contains $script:Target
    $enc = ''; $kbps = 0
    if ($lossless) {
        $encs = @(Get-EncodingOptions $script:Target)
        $i = [math]::Max(0, $script:EncCombo.SelectedIndex)
        $enc = $encs[$i][0]
    } else {
        $kbps = [int](Get-KbpsOptions)[[math]::Max(0, $script:EncCombo.SelectedIndex)]
    }
    $ch = @(0, 1, 2)[[math]::Max(0, $script:ChCombo.SelectedIndex)]
    $rate = [int]@(Get-RateOptions $script:Target)[[math]::Max(0, $script:RateCombo.SelectedIndex)]
    [pscustomobject]@{ Target = $script:Target; Enc = $enc; Ch = $ch; Rate = $rate; Kbps = $kbps }
}

# True when the current choice needs ffmpeg: any type except PCM WAV.
function Test-NeedsFfmpeg {
    $o = Get-CurrentOptions
    if ($o.Target -ne 'WAV') { return $true }
    return (@('pcm8', 'pcm16', 'pcm24', 'pcm32') -notcontains $o.Enc)
}

# Fills the encoding or bitrate, channels and sample rate lists for the current output type, and selects the given values.
function Set-OptionLists {
    param([string]$Enc, [int]$Ch, [int]$Rate, [int]$Kbps)
    $script:Updating = $true
    $lossless = $script:Lossless -contains $script:Target
    $script:EncCombo.Items.Clear()
    if ($lossless) {
        $script:EncLabel.Text = 'Encoding'
        $encs = @(Get-EncodingOptions $script:Target)
        foreach ($e in $encs) { [void]$script:EncCombo.Items.Add($e[1]) }
        $idx = 0
        for ($i = 0; $i -lt $encs.Count; $i++) { if ($encs[$i][0] -eq $Enc) { $idx = $i } }
        $script:EncCombo.SelectedIndex = $idx
    } else {
        $script:EncLabel.Text = 'Bitrate'
        $kb = @(Get-KbpsOptions)
        foreach ($k in $kb) { [void]$script:EncCombo.Items.Add(('{0} kbps' -f $k)) }
        $idx = [array]::IndexOf($kb, $(if ($Kbps -gt 0) { $Kbps } else { 128 }))
        if ($idx -lt 0) { $idx = [array]::IndexOf($kb, 128) }
        $script:EncCombo.SelectedIndex = $idx
    }
    $script:ChCombo.Items.Clear()
    foreach ($c in 0, 1, 2) { [void]$script:ChCombo.Items.Add((Get-ChannelName $c)) }
    $script:ChCombo.SelectedIndex = [math]::Max(0, [array]::IndexOf(@(0, 1, 2), $Ch))
    $script:RateCombo.Items.Clear()
    $rates = @(Get-RateOptions $script:Target)
    foreach ($r in $rates) { [void]$script:RateCombo.Items.Add((Get-RateName $r)) }
    $script:RateCombo.SelectedIndex = [math]::Max(0, [array]::IndexOf($rates, $Rate))
    $script:Updating = $false
    Update-DisabledFlags
    Update-DefaultMarks
}

# Adds "(default)" after the options that match the chosen use case, and refreshes the hint line.
function Update-DefaultMarks {
    $uc = Get-UseCase $script:UseCaseId
    $script:Updating = $true
    $mark = { param($combo, $names, $defaultIndex)
        $sel = $combo.SelectedIndex
        for ($i = 0; $i -lt $names.Count; $i++) {
            $combo.Items[$i] = $names[$i] + $(if ($i -eq $defaultIndex) { ' (default)' } else { '' })
        }
        $combo.SelectedIndex = $sel
    }
    $isCustom = ($uc.Id -eq 'custom')
    if ($script:Lossless -contains $script:Target) {
        $encs = @(Get-EncodingOptions $script:Target)
        $names = @($encs | ForEach-Object { $_[1] })
        $di = -1
        if (-not $isCustom -and $uc.Target -eq $script:Target) { for ($i = 0; $i -lt $encs.Count; $i++) { if ($encs[$i][0] -eq $uc.Enc) { $di = $i } } }
    } else {
        $kb = @(Get-KbpsOptions)
        $names = @($kb | ForEach-Object { '{0} kbps' -f $_ })
        $di = -1
        if (-not $isCustom -and $uc.Target -eq $script:Target) { $di = [array]::IndexOf($kb, $uc.Kbps) }
    }
    & $mark $script:EncCombo $names $di
    $chNames = @(0, 1, 2 | ForEach-Object { Get-ChannelName $_ })
    & $mark $script:ChCombo $chNames $(if ($isCustom) { -1 } else { [array]::IndexOf(@(0, 1, 2), $uc.Ch) })
    $rates = @(Get-RateOptions $script:Target)
    $rNames = @($rates | ForEach-Object { Get-RateName $_ })
    & $mark $script:RateCombo $rNames $(if ($isCustom) { -1 } else { [array]::IndexOf($rates, $uc.Rate) })
    $script:Updating = $false
    Update-OptionHint
}

# Writes the grey line under the options: what the use case is for, the size per minute, and any ffmpeg need.
function Update-OptionHint {
    $uc = Get-UseCase $script:UseCaseId
    $o = Get-CurrentOptions
    $text = $uc.Hint
    $perMin = 0.0
    if ($script:Lossless -contains $o.Target) {
        if ($o.Rate -gt 0 -and $o.Ch -gt 0) {
            $bytes = @{ pcm8 = 1; pcm16 = 2; pcm24 = 3; pcm32 = 4; f32 = 4; alaw = 1; mulaw = 1 }[$o.Enc]
            if ($o.Target -eq 'FLAC') { $bytes = $bytes * 0.55 }
            $perMin = $o.Rate * $o.Ch * $bytes * 60 / 1MB
        }
    } else { $perMin = $o.Kbps * 1000 / 8 * 60 / 1MB }
    if ($perMin -gt 0) {
        $text += (' About {0:0.0} MB per minute' -f $perMin)
        if ($o.Target -eq 'WAV') { $text += (', so 5 MB holds about {0:0.#} minutes.' -f (5 / $perMin)) } else { $text += '.' }
    }
    $script:OptionHint.Text = $text
    $script:OptionHint.ForeColor = $script:Muted
    if ((Test-NeedsFfmpeg) -and -not $script:Ffmpeg) {
        $script:OptionHint.Text = 'These settings need ffmpeg. Install it from Settings. ' + $text
        $script:OptionHint.ForeColor = $script:Amber
    }
    if ($script:FileList -and $script:StatusLabel -and $script:OutputCombo -and $script:ConvertButton) { Update-MainState }
}

# Switches the use case to Custom when an option no longer matches the chosen use case (the output type may differ).
function Sync-UseCase {
    if ($script:UseCaseId -eq 'custom') { return }
    $uc = Get-UseCase $script:UseCaseId
    $o = Get-CurrentOptions
    $same = ($o.Target -eq $uc.Target) -and ($o.Ch -eq $uc.Ch) -and ($o.Rate -eq $uc.Rate)
    if ($same -and ($script:Lossless -contains $o.Target)) { $same = ($o.Enc -eq $uc.Enc) }
    elseif ($same) { $same = ($o.Kbps -eq $uc.Kbps) }
    if (-not $same) {
        $script:UseCaseId = 'custom'
        $script:Updating = $true
        $script:UseCaseCombo.SelectedIndex = [array]::IndexOf(@((Get-UseCases).Id), 'custom')
        $script:Updating = $false
        Update-DefaultMarks
    }
}

# Chooses a use case: sets the output type and every option to its defaults.
function Set-UseCase {
    param([string]$Id)
    $uc = Get-UseCase $Id
    $script:UseCaseId = $uc.Id
    $script:Updating = $true
    $script:UseCaseCombo.SelectedIndex = [array]::IndexOf(@((Get-UseCases).Id), $uc.Id)
    $script:Target = $uc.Target
    $script:TargetCombo.SelectedIndex = [array]::IndexOf($script:Targets, $uc.Target)
    $script:Updating = $false
    Set-OptionLists -Enc $uc.Enc -Ch $uc.Ch -Rate $uc.Rate -Kbps $uc.Kbps
}

# Stores the current choices so the app can reopen with them.
function Save-LastUsed {
    $o = Get-CurrentOptions
    $script:Config.LastUseCase = $script:UseCaseId
    $script:Config.LastTarget = $o.Target
    $script:Config.LastEnc = $o.Enc
    $script:Config.LastCh = $o.Ch
    $script:Config.LastRate = $o.Rate
    $script:Config.LastKbps = $o.Kbps
    Save-Config
}

# Sets the starting choices: the last used ones, or the default use case when remembering is off.
function Initialize-Selection {
    if ($script:Config.RememberLast) {
        $script:UseCaseId = $script:Config.LastUseCase
        $script:Target = [string]$script:Config.LastTarget
        $script:Updating = $true
        $script:UseCaseCombo.SelectedIndex = [array]::IndexOf(@((Get-UseCases).Id), $script:UseCaseId)
        $script:TargetCombo.SelectedIndex = [array]::IndexOf($script:Targets, $script:Target)
        $script:Updating = $false
        Set-OptionLists -Enc $script:Config.LastEnc -Ch $script:Config.LastCh -Rate $script:Config.LastRate -Kbps $script:Config.LastKbps
    } else {
        Set-UseCase $script:Config.DefaultUseCase
    }
}

# Puts finished rows back to Ready, used when the output choices change.
function Reset-DoneRows {
    foreach ($i in $script:FileList.Items) {
        if ($i.SubItems[7].Text -notlike 'Ready*' -and $i.SubItems[7].Text -notlike 'Edited*' -and $i.SubItems[7].Text -notlike 'Converting*') { $i.SubItems[7].Text = 'Ready'; $i.ToolTipText = ''; $i.ForeColor = $script:Muted }
    }
}

# ---------------------------------------------------------------------------
# Files and conversion
# ---------------------------------------------------------------------------

# Describes a file for the list columns: codec, sample rate, channels, bit depth or bitrate, length and size. Windows reads it first, ffprobe is the fallback.
function Get-FileDetails {
    param([string]$Path)
    $size = (Get-Item -LiteralPath $Path).Length
    $sizeText = if ($size -ge 1MB) { '{0:N1} MB' -f ($size / 1MB) } else { '{0:N0} KB' -f ($size / 1KB) }
    $d = @{ Format = ''; Rate = ''; Ch = ''; Quality = ''; Length = ''; Size = $sizeText; RateHz = 0; ChN = 0; Secs = 0.0 }
    try {
        $f = [MediaConvert.Converter]::Probe($Path) -split '\|'
        $rate = [int]$f[1]; $ch = [int]$f[2]; $bits = [int]$f[3]; $bps = [int]$f[4]; $secs = [double]::Parse($f[5], [Globalization.CultureInfo]::InvariantCulture)
        $d.Format = $f[0]; $d.RateHz = $rate; $d.ChN = $ch
        if ($rate) { $d.Rate = '{0:0.###} kHz' -f ($rate / 1000) }
        if ($ch) { $d.Ch = $(if ($ch -eq 1) { 'Mono' } elseif ($ch -eq 2) { 'Stereo' } else { "$ch ch" }) }
        if ($f[0] -like 'PCM*' -and $bits) { $d.Quality = "$bits-bit" }
        elseif ($bps) { $d.Quality = '{0} kbps' -f [int]($bps * 8 / 1000) }
        if ($secs -le 0 -and $bps -gt 0) { $secs = $size / $bps }
        $d.Secs = [double]$secs
        if ($secs -gt 0) { $d.Length = [timespan]::FromSeconds([math]::Round($secs)).ToString('m\:ss') }
    } catch {
        $probe = if ($script:Ffmpeg) { Join-Path (Split-Path $script:Ffmpeg.Path) 'ffprobe.exe' } else { $null }
        if ($probe -and (Test-Path -LiteralPath $probe)) {
            try {
                $o = & $probe -v error -select_streams a:0 -show_entries 'stream=codec_name,sample_rate,channels,bit_rate:format=duration' -of 'default=nw=1' $Path 2>$null
                $h = @{}; foreach ($l in $o) { if ($l -match '^(\w+)=(.*)$') { $h[$Matches[1]] = $Matches[2] } }
                if ($h.codec_name) { $d.Format = $h.codec_name.ToUpper() }
                if ($h.channels -match '^\d+$') { $d.ChN = [int]$h.channels }
                if ($h.sample_rate -match '^\d+$') { $d.RateHz = [int]$h.sample_rate }
                if ($h.sample_rate -match '^\d+$') { $d.Rate = '{0:0.###} kHz' -f ([int]$h.sample_rate / 1000) }
                if ($h.channels -match '^\d+$') { $d.Ch = $(if ($h.channels -eq '1') { 'Mono' } elseif ($h.channels -eq '2') { 'Stereo' } else { $h.channels + ' ch' }) }
                if ($h.bit_rate -match '^\d+$') { $d.Quality = '{0} kbps' -f [int]([int64]$h.bit_rate / 1000) }
                $secs = 0.0
                if ([double]::TryParse([string]$h.duration, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$secs) -and $secs -gt 0) { $d.Secs = $secs; $d.Length = [timespan]::FromSeconds([math]::Round($secs)).ToString('m\:ss') }
            } catch { }
        }
    }
    return $d
}

# Adds files (or the supported files inside dropped folders) to the list, skipping ones already there.
function Add-InputFiles {
    param([string[]]$Paths)
    foreach ($p in $Paths) {
        if (-not $p) { continue }
        $found = @()
        if (Test-Path -LiteralPath $p -PathType Container) {
            $found = @(Get-ChildItem -LiteralPath $p -File -Recurse | Where-Object { $script:InputExtensions -contains $_.Extension.ToLower() } | ForEach-Object { $_.FullName })
        } elseif (Test-Path -LiteralPath $p -PathType Leaf) {
            if ($script:InputExtensions -contains ([IO.Path]::GetExtension($p).ToLower())) { $found = @($p) }
            else { Write-Log ('Skipped, not a supported type: ' + $p) }
        }
        foreach ($f in $found) {
            $exists = $false
            foreach ($item in $script:FileList.Items) { if ($item.Tag -eq $f) { $exists = $true } }
            if ($exists) { continue }
            $li = New-Object System.Windows.Forms.ListViewItem([IO.Path]::GetFileName($f))
            $li.Tag = $f
            $d = Get-FileDetails $f
            foreach ($cell in $d.Format, $d.Rate, $d.Ch, $d.Quality, $d.Length, $d.Size, 'Ready', ([string][char]0x2715)) { [void]$li.SubItems.Add($cell) }
            $script:Edits[$f] = [pscustomobject]@{ Start = 0.0; End = [double]$d.Secs; Left = $true; Right = $true; Secs = [double]$d.Secs; Ch = [int]$d.ChN; Rate = [int]$d.RateHz; Repeat = 1; Gain = 0.0; Norm = $false }
            $li.ForeColor = $script:Muted
            [void]$script:FileList.Items.Add($li)
        }
    }
    Update-MainState
}

# Rounds a number to the given decimal places (typed so PowerShell picks the right overload).
function Get-Rounded {
    param([double]$Value, [int]$Places)
    return [math]::Round($Value, $Places)
}

# Tells whether a list entry is a silent spacer rather than a real file.
function Test-IsSilence {
    param([string]$Path)
    return ($Path -like 'silence:*')
}

# Adds a silent spacer row to the list (in join mode it plays as a pause between files); At is the row position, -1 for the end.
function Add-SilenceRow {
    param([double]$Secs = 1.0, [int]$At = -1)
    $script:SilenceCount++
    $tag = 'silence:' + $script:SilenceCount
    $li = New-Object System.Windows.Forms.ListViewItem('(Gap)')
    $li.Tag = $tag
    foreach ($cell in '-', '', '', '', ('{0:0.###} s' -f $Secs), '', 'Edited', ([string][char]0x2715)) { [void]$li.SubItems.Add($cell) }
    $script:Edits[$tag] = [pscustomobject]@{ Start = 0.0; End = $Secs; Left = $true; Right = $true; Secs = $Secs; Ch = 1; Rate = 0; Repeat = 1; Gain = 0.0; Norm = $false; Kind = 'silence' }
    $li.ForeColor = $script:Muted
    $li.Checked = $true
    if ($At -ge 0 -and $At -lt $script:FileList.Items.Count) { [void]$script:FileList.Items.Insert($At, $li) } else { [void]$script:FileList.Items.Add($li) }
    Update-MainState
    return $tag
}

# Writes a WAV of pure silence with the given format and length.
function New-SilenceWav {
    param([string]$Dest, [int]$Rate, [int]$Ch, [int]$Bits, [double]$Secs)
    $frame = $Ch * $Bits / 8
    $data = [int]([math]::Round($Secs * $Rate) * $frame)
    $fs = [IO.File]::Create($Dest)
    try {
        $w = New-Object IO.BinaryWriter($fs)
        $w.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $w.Write([int](36 + $data)); $w.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
        $w.Write([int]16); $w.Write([int16]1); $w.Write([int16]$Ch); $w.Write([int]$Rate); $w.Write([int]($Rate * $frame)); $w.Write([int16]$frame); $w.Write([int16]$Bits)
        $w.Write([Text.Encoding]::ASCII.GetBytes('data')); $w.Write([int]$data)
        $zero = New-Object byte[] 65536
        $left = $data
        while ($left -gt 0) { $n = [math]::Min($left, $zero.Length); $w.Write($zero, 0, $n); $left -= $n }
        $w.Flush()
    } finally { $fs.Dispose() }
}

# Makes the WAV piece for one list entry: silence is created, a file is converted with its trim and channel choice.
function Convert-Piece {
    param([string]$Source, [string]$Dest, [int]$Rate, [int]$Ch, [int]$Bits)
    if (Test-IsSilence $Source) { New-SilenceWav -Dest $Dest -Rate $Rate -Ch $Ch -Bits $Bits -Secs ([double]$script:Edits[$Source].Secs) }
    else { Convert-Segment -Source $Source -Dest $Dest -Rate $Rate -Ch $Ch -Bits $Bits }
}

# Returns how long an entry plays for in the joined output: its trimmed length times its loop count, or the silence length.
function Get-ItemSeconds {
    param([string]$Tag)
    $e = $script:Edits[$Tag]
    if (-not $e) { return 0.0 }
    if (Test-IsSilence $Tag) { return [double]$e.Secs }
    return [math]::Max(0.01, [double]($e.End - $e.Start)) * (Get-ClipRepeat $Tag)
}

# Returns the rows that are ticked, in list order: these are the files that get converted, played or joined.
function Get-Included {
    return @($script:FileList.Items | Where-Object { $_.Checked })
}

# True when the ticked files are being joined into one output (the output choice says joined and two or more rows are ticked).
function Test-JoinMode {
    return [bool]($script:OutputCombo -and $script:OutputCombo.SelectedIndex -eq 1 -and (Get-Included).Count -ge 2)
}

# Returns how many times a clip repeats on its own: when joining, the loop applies to the whole joined track instead, so clips repeat once.
function Get-ClipRepeat {
    param([string]$Tag)
    if (Test-JoinMode) { return 1 }
    $e = $script:Edits[$Tag]
    if (-not $e) { return 1 }
    return [math]::Max(1, [int]$e.Repeat)
}

# Returns a file's waveform, reading it once and keeping it for the strip and the editor.
function Get-CachedWave {
    param([string]$Path)
    if (-not $script:WaveCache.ContainsKey($Path)) { $script:WaveCache[$Path] = Get-WaveData $Path }
    return $script:WaveCache[$Path]
}

# Returns the loudest peak (0 to 1) of a file's cached waveform, used to draw normalized levels.
function Get-ClipPeak {
    param([string]$Tag)
    $wave = $script:WaveCache[$Tag]
    if (-not $wave) { return 1.0 }
    $m = 0.0
    foreach ($v in $wave.Peaks) { $a = [math]::Abs($v); if ($a -gt $m) { $m = $a } }
    return $(if ($m -gt 0) { $m } else { 1.0 })
}

# Draws the joined timeline as one professional track: a time ruler, a name bar, and every clip and silence in order as one waveform, with the clip being edited outlined and its trim handles, the total length, and the play position.
function Write-Strip {
    param($G, [int]$W, [int]$H)
    $G.Clear([Drawing.Color]::White)
    $script:StripRects = @()
    $tags = @(Get-Included | ForEach-Object { [string]$_.Tag })
    $n = $tags.Count
    if ($n -eq 0) { return }
    $durs = @($tags | ForEach-Object { Get-ItemSeconds $_ })
    $script:StripDurs = $durs
    $total = ($durs | Measure-Object -Sum).Sum
    if ($total -le 0) { $total = 1 }
    $pps = $(if ($script:StripPps) { [double]$script:StripPps } else { $W / $total })
    $rulerH = 18; $nameH = 16; $waveTop = $rulerH + $nameH
    $mid = [int](($waveTop + $H) / 2); $half = [int](($H - $waveTop) / 2) - 3
    $fmt = New-Object Drawing.StringFormat
    $fmt.Trimming = [Drawing.StringTrimming]::EllipsisCharacter; $fmt.FormatFlags = [Drawing.StringFormatFlags]::NoWrap
    $textBrush = New-Object Drawing.SolidBrush($script:Text)
    $mutedBrush = New-Object Drawing.SolidBrush($script:Muted)
    $wavePen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(43, 108, 223), 1)
    $G.FillRectangle((New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(246, 247, 250))), 0, 0, $W, $rulerH)
    $stripLanes = 1
    foreach ($tg in $tags) { if (-not (Test-IsSilence $tg) -and $script:WaveCache[$tg] -and [int]$script:WaveCache[$tg].Ch -ge 2) { $stripLanes = 2 } }
    $laneH2 = [int](($H - $waveTop) / $stripLanes); $half2 = [int]($laneH2 / 2) - 3
    $offPen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(190, 195, 202), 1)
    $x = 0.0
    for ($i = 0; $i -lt $n; $i++) {
        $tag = $tags[$i]
        $bw = [math]::Max(3, $durs[$i] * $pps)
        $x0 = [int]$x; $x1 = [int]($x + $bw)
        $script:StripRects += , @($x0, $x1, $tag)
        $e = $script:Edits[$tag]
        $silent = Test-IsSilence $tag
        if ($silent) {
            $G.FillRectangle((New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(253, 244, 226))), $x0, $rulerH, ($x1 - $x0), ($H - $rulerH))
            $G.FillRectangle((New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(246, 222, 172))), $x0, $rulerH, ($x1 - $x0), $nameH)
            $G.DrawLine((New-Object Drawing.Pen([Drawing.Color]::FromArgb(214, 160, 70), 1)), $x0, $mid, $x1, $mid)
            $label = 'Gap ' + ('{0:0.###} s' -f $e.Secs)
        } else {
            $G.FillRectangle((New-Object Drawing.SolidBrush($(if ($i % 2 -eq 0) { [Drawing.Color]::FromArgb(250, 251, 254) } else { [Drawing.Color]::FromArgb(244, 247, 253) }))), $x0, $waveTop, ($x1 - $x0), ($H - $waveTop))
            $G.FillRectangle((New-Object Drawing.SolidBrush($(if ($i % 2 -eq 0) { [Drawing.Color]::FromArgb(214, 226, 248) } else { [Drawing.Color]::FromArgb(198, 213, 243) }))), $x0, $rulerH, ($x1 - $x0), $nameH)
            $G.DrawLine((New-Object Drawing.Pen([Drawing.Color]::FromArgb(225, 228, 233), 1)), $x0, $mid, $x1, $mid)
            $label = [IO.Path]::GetFileName($tag)
            $wave = $script:WaveCache[$tag]
            if ($wave -and $e.Secs -gt 0 -and $e.End -gt $e.Start) {
                $rep = Get-ClipRepeat $tag
                $lanes = [math]::Max(1, [int]$wave.Ch)
                $scale = 1.0
                if ($e.Norm) { $scale = 0.891 / (Get-ClipPeak $tag) } elseif ([math]::Abs([double]$e.Gain) -gt 0.01) { $scale = [math]::Pow(10.0, [double]$e.Gain / 20.0) }
                for ($px = 0; $px -lt ($x1 - $x0); $px++) {
                    $frac = ((($px + 0.5) / [double]($x1 - $x0)) * $rep) % 1.0
                    $col = [math]::Min($wave.Cols - 1, [math]::Max(0, [int](($e.Start + $frac * ($e.End - $e.Start)) / $e.Secs * $wave.Cols)))
                    for ($lane = 0; $lane -lt $stripLanes; $lane++) {
                        $c = [math]::Min($lane, $lanes - 1)
                        $on = $(if ($lanes -eq 1) { $true } elseif ($c -eq 0) { $e.Left } else { $e.Right })
                        $idx = ($c * $wave.Cols + $col) * 2
                        $amp = [math]::Max([math]::Abs($wave.Peaks[$idx]), [math]::Abs($wave.Peaks[$idx + 1]))
                        $laneMid = $waveTop + $lane * $laneH2 + [int]($laneH2 / 2)
                        $hh = [int]([math]::Min(1.0, $amp * $scale) * $half2)
                        $G.DrawLine($(if ($on) { $wavePen } else { $offPen }), $x0 + $px, $laneMid - $hh, $x0 + $px, $laneMid + $hh)
                    }
                }
            }
        }
        if (($x1 - $x0) -gt 34) { $G.DrawString($label, $script:FontSmall, $textBrush, (New-Object Drawing.RectangleF(($x0 + 4), ($rulerH + 1), [math]::Max(1, ($x1 - $x0 - 8)), $nameH)), $fmt) }
        $G.DrawLine((New-Object Drawing.Pen([Drawing.Color]::FromArgb(170, 176, 186), 1)), $x1, $rulerH, $x1, $H)
        $x += $bw
    }

    # time ruler for the whole joined track
    $tickPen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(170, 176, 186), 1)
    $step = 300.0
    foreach ($cand in 0.05, 0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300) { if ($cand * $pps -ge 64) { $step = $cand; break } }
    for ($t = 0.0; $t -le $total + 0.0001; $t += $step) {
        $tx = [int]($t * $pps)
        $G.DrawLine($tickPen, $tx, 11, $tx, $rulerH)
        if ($tx -lt ($W - 90)) { $G.DrawString(('{0:0.###} s' -f $t), $script:FontSmall, $mutedBrush, ($tx + 2), 0) }
    }
    $totalText = 'Total ' + ('{0:0.000} s' -f $total)
    $sz = $G.MeasureString($totalText, $script:FontSmall)
    $G.FillRectangle((New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(246, 247, 250))), ($W - $sz.Width - 6), 0, ($sz.Width + 6), ($rulerH - 1))
    $G.DrawString($totalText, $script:FontSmall, $textBrush, ($W - $sz.Width - 3), 0)

    # outline and trim handles on the entry being edited
    foreach ($r in $script:StripRects) {
        if ($r[2] -ne $script:EditPath -and $r[2] -ne $script:GapPath) { continue }
        $G.DrawRectangle((New-Object Drawing.Pen($script:Accent, 2)), $r[0], ($rulerH + 1), ($r[1] - $r[0] - 1), ($H - $rulerH - 3))
        $hy = $mid - 18
        if (-not (Test-IsSilence $r[2])) { Write-Handle $G ([math]::Max(0, $r[0] - 5)) $hy 10 36 $script:Green }
        Write-Handle $G ([math]::Min($W - 10, $r[1] - 5)) $hy 10 36 $(if (Test-IsSilence $r[2]) { $script:Amber } else { $script:Red })
    }
    if ($script:PlayWatch -and $script:PlayWatch.IsRunning -and $script:PlayLength -gt 0 -and $script:PlaySegs) {
        $t = [math]::Min($script:PlayBase + $script:PlayWatch.Elapsed.TotalSeconds, $script:PlayLength)
        if ($script:PlayPass -gt 0) { $t = $t % $script:PlayPass }
        $segs = $script:PlaySegs
        for ($k = 0; $k -lt $segs.Count; $k++) {
            if ($t -le $segs[$k].Secs -or $k -eq ($segs.Count - 1)) {
                foreach ($rr in $script:StripRects) {
                    if ($rr[2] -ne $segs[$k].Tag) { continue }
                    $px = [int]($rr[0] + [math]::Min(1.0, $t / [math]::Max(0.001, $segs[$k].Secs)) * ($rr[1] - $rr[0]))
                    $G.DrawLine((New-Object Drawing.Pen($script:Text, 2)), $px, 0, $px, $H)
                }
                break
            }
            $t -= $segs[$k].Secs
        }
    }
    if (($script:CueDrag -or -not (Test-Playing)) -and $script:Cue -gt 0 -and $script:StripRects.Count -gt 0) {
        $sumD = 0.0; foreach ($dd in $durs) { $sumD += $dd }
        $r0 = $script:StripRects[0][0]; $rn = $script:StripRects[$script:StripRects.Count - 1][1]
        Write-Cue $G ([int]($r0 + [math]::Min(1.0, $script:Cue / [math]::Max(0.001, $sumD)) * ($rn - $r0))) $H
    }
}
# Loads the waveforms of every file in the list so the joined strip can draw them.
function Initialize-StripWaves {
    [Windows.Forms.Cursor]::Current = [Windows.Forms.Cursors]::WaitCursor
    foreach ($i in $script:FileList.Items) {
        $tag = [string]$i.Tag
        if (Test-IsSilence $tag) { continue }
        $w = Get-CachedWave $tag
        $e = $script:Edits[$tag]
        if ($w -and $e -and $w.Secs -gt 0 -and [math]::Abs($w.Secs - $e.Secs) -gt 0.01) {
            if ([math]::Abs($e.End - $e.Secs) -lt 0.01 -or $e.End -gt $w.Secs) { $e.End = [double]$w.Secs }
            $e.Secs = [double]$w.Secs
        }
    }
    [Windows.Forms.Cursor]::Current = [Windows.Forms.Cursors]::Default
}
# Sets the status text and colour of one list row.
function Set-RowStatus {
    param($Item, [string]$Text, $Colour, [string]$Tip = '')
    $Item.SubItems[7].Text = $Text
    $Item.ToolTipText = $Tip
    $Item.ForeColor = $Colour
    $Item.EnsureVisible()
    [System.Windows.Forms.Application]::DoEvents()
}

# Works out where the converted file goes, applying the "if it already exists" setting; returns $null when the file should be skipped.
function Resolve-OutputPath {
    param([string]$Source, [string]$Extension)
    $dir = [IO.Path]::GetDirectoryName($Source)
    $custom = [string]$script:Config.OutputFolder
    if ($custom) {
        try {
            if (-not (Test-Path -LiteralPath $custom)) { New-Item -ItemType Directory -Path $custom -Force | Out-Null }
            $dir = $custom
        } catch { throw ('The output folder cannot be used: ' + $_.Exception.Message) }
    }
    $base = [IO.Path]::GetFileNameWithoutExtension($Source)
    $out = Join-Path $dir ($base + $Extension)
    $sameAsSource = ($out -eq $Source)
    if (-not $sameAsSource -and -not (Test-Path -LiteralPath $out)) { return $out }
    $mode = $script:Config.IfExists
    if ($sameAsSource) { $mode = 'KeepBoth' }
    switch ($mode) {
        'Replace' { return $out }
        'KeepBoth' {
            $n = 1
            do { $out = Join-Path $dir ('{0} ({1}){2}' -f $base, $n, $Extension); $n++ } while (Test-Path -LiteralPath $out)
            return $out
        }
        default {
            $answer = [System.Windows.Forms.MessageBox]::Show(("{0}{1} already exists.`r`n`r`nYes replaces it, No skips this file." -f $base, $Extension), $script:AppName, 'YesNo', 'Question')
            if ($answer -eq 'Yes') { return $out }
            return $null
        }
    }
}

# Converts one file to a temporary name: PCM WAV uses Windows first (and ffmpeg if Windows cannot read the file), everything else uses ffmpeg. Returns the length in seconds, or 0 if unknown.
function Convert-OneFile {
    param([string]$Source, [string]$Temp, $Opt, $Callback)
    $ed = Get-EditParams $Source
    $pcm = @{ pcm8 = 8; pcm16 = 16; pcm24 = 24; pcm32 = 32 }
    if ($Opt.Target -eq 'WAV' -and $pcm.ContainsKey($Opt.Enc)) {
        try {
            $rate = $Opt.Rate; $ch = $Opt.Ch
            if ($rate -eq 0 -or ($ch -eq 0 -and $ed.Pick -eq 0)) {
                $f = [MediaConvert.Converter]::Probe($Source) -split '\|'
                if ($rate -eq 0) { $rate = [int]$f[1] }
                if ($ch -eq 0) { $ch = [int]$f[2] }
            }
            if ($ed.Pick -gt 0) { $ch = $(if ($Opt.Ch -eq 2) { 2 } else { 1 }) }
            return [MediaConvert.Converter]::ToWav($Source, $Temp, $rate, $ch, $pcm[$Opt.Enc], $ed.Start, $ed.End, $ed.Pick, $Callback)
        } catch {
            if (-not $script:Ffmpeg) { throw }
            Write-Log ('Windows could not read {0} ({1}), trying ffmpeg' -f $Source, $_.Exception.Message)
            if (Test-Path -LiteralPath $Temp) { Remove-Item -LiteralPath $Temp -Force -ErrorAction SilentlyContinue }
        }
    }
    if (-not $script:Ffmpeg) { throw 'This output needs ffmpeg, install it from Settings' }
    Invoke-Ffmpeg -Source $Source -Dest $Temp -Options (Get-FfmpegOptions $Opt $ed.Pick) -Start $ed.Start -End $ed.End
    return 0
}

# Converts every ticked row with the chosen output and shows Complete when done.
function Invoke-ConvertAll {
    if ($script:Busy -or (Get-Included).Count -eq 0) { return }
    Stop-Preview
    if (Test-JoinMode) { Invoke-JoinAll; return }
    Stop-CloseCountdown
    $script:Busy = $true
    Update-MainState
    $opt = Get-CurrentOptions
    $ext = '.' + $opt.Target.ToLower()
    $teams = ($script:UseCaseId -in 'phone', 'teams16')
    $ok = 0; $failed = 0; $skipped = 0; $big = 0; $lastError = ''
    $script:StatusLabel.ForeColor = $script:Text
    $script:StatusLabel.Text = 'Converting...'
    $callback = [Action[double]]{ param($p) $script:Progress.Value = [int]([math]::Min(100, $p * 100)); [System.Windows.Forms.Application]::DoEvents() }

    foreach ($item in @(Get-Included)) {
        if ($item.SubItems[7].Text -like 'Saved*' -or $item.SubItems[7].Text -like 'Over*' -or $item.SubItems[7].Text -like 'Joined*') { continue }
        $src = [string]$item.Tag
        if (Test-IsSilence $src) { continue }
        $script:Progress.Value = 0
        $tmp = $null
        try {
            if (-not (Test-Path -LiteralPath $src)) { throw 'The file is no longer there' }
            $out = Resolve-OutputPath -Source $src -Extension $ext
            if (-not $out) { Set-RowStatus $item 'Skipped' $script:Muted; $skipped++; continue }
            Set-RowStatus $item 'Converting...' $script:Text
            $tmp = $out + '.part'
            if ([int]$script:Edits[$src].Repeat -gt 1 -or (Test-HasVolume $src)) { Convert-Joined -Paths @($src) -Temp $tmp -Opt $opt; $secs = 0 }
            else { $secs = Convert-OneFile -Source $src -Temp $tmp -Opt $opt -Callback $callback }
            Move-Item -LiteralPath $tmp -Destination $out -Force
            $size = (Get-Item -LiteralPath $out).Length
            $label = 'Saved - ' + $(if ($size -ge 1MB) { '{0:N1} MB' -f ($size / 1MB) } else { '{0:N0} KB' -f ($size / 1KB) })
            if ($opt.Target -eq 'WAV' -and $teams -and $size -gt $script:TeamsLimitBytes) {
                Set-RowStatus $item 'Over 5 MB limit' $script:Amber ($label + ' - over the 5 MB Teams limit, use a shorter clip')
                $big++
            } else {
                Set-RowStatus $item $label $script:Green
            }
            $script:Outputs[$src] = $out
            Write-Log ('Converted {0} -> {1}' -f $src, $out)
            $ok++
        } catch {
            if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            $lastError = $_.Exception.Message
            Set-RowStatus $item 'Failed' $script:Red ($lastError + '. The original is untouched.')
            Write-Log ('Failed {0}: {1}' -f $src, $_.Exception.Message)
            $failed++
        }
    }
    $script:Progress.Value = 0
    $script:Busy = $false
    if ($failed -eq 0 -and $ok -gt 0) {
        $msg = 'Complete - {0} converted' -f $ok
        if ($skipped) { $msg += ', {0} skipped' -f $skipped }
        if ($big) { $msg += ', {0} over the 5 MB Teams limit' -f $big }
        $script:StatusLabel.Text = $msg
        $script:StatusLabel.ForeColor = $(if ($big) { $script:Amber } else { $script:Green })
        if ($script:Config.CloseEnabled -and -not $big) { Start-CloseCountdown $msg }
    } elseif ($failed -gt 0) {
        $script:StatusLabel.Text = '{0} converted, {1} failed: {2}' -f $ok, $failed, $lastError
        $script:StatusLabel.ForeColor = $script:Red
    } else {
        $script:StatusLabel.Text = 'Nothing to convert.'
    }
    Update-MainState
}

# Opens the folder holding the selected file's output (or the first row's), selecting the new file if it exists.
function Open-OutputFolder {
    $item = $null
    if ($script:FileList.SelectedItems.Count -gt 0) { $item = $script:FileList.SelectedItems[0] }
    elseif ($script:FileList.Items.Count -gt 0) { $item = $script:FileList.Items[0] }
    if (-not $item) { return }
    $src = [string]$item.Tag
    $out = $script:Outputs[$src]
    if ($out -and (Test-Path -LiteralPath $out)) { Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $out) }
    else { Start-Process explorer.exe -ArgumentList ('"{0}"' -f [IO.Path]::GetDirectoryName($src)) }
}

# Returns the trim and channel choice for a file as start seconds, end seconds (0 = to the end) and pick (0 both, 1 left, 2 right).
function Get-EditParams {
    param([string]$Path)
    $e = $script:Edits[$Path]
    $start = 0.0; $end = 0.0; $pick = 0
    if ($e) {
        if ($e.Start -gt 0.005) { $start = [double]$e.Start }
        if ($e.Secs -gt 0 -and $e.End -gt 0 -and $e.End -lt $e.Secs - 0.005) { $end = [double]$e.End }
        if ($e.Ch -ge 2) {
            if ($e.Left -and -not $e.Right) { $pick = 1 } elseif ($e.Right -and -not $e.Left) { $pick = 2 }
        }
    }
    return [pscustomobject]@{ Start = $start; End = $end; Pick = $pick }
}

# Writes a time in seconds as m:ss.fff.
function Format-Time {
    param([double]$Seconds)
    return [timespan]::FromTicks([long]((Get-Rounded ([math]::Max(0.0, [double]$Seconds)) 3) * 1e7)).ToString('m\:ss\.fff')
}

# Converts one file to a standard PCM WAV at the given format, applying that file's trim and channel choice; used for joining and previewing.
function Convert-Segment {
    param([string]$Source, [string]$Dest, [int]$Rate, [int]$Ch, [int]$Bits)
    $ed = Get-EditParams $Source
    $outCh = $Ch
    if ($ed.Pick -gt 0) { $outCh = $(if ($Ch -eq 2) { 2 } else { 1 }) }
    try {
        [void][MediaConvert.Converter]::ToWav($Source, $Dest, $Rate, $outCh, $Bits, $ed.Start, $ed.End, $ed.Pick, $null)
    } catch {
        if (-not $script:Ffmpeg) { throw }
        if (Test-Path -LiteralPath $Dest) { Remove-Item -LiteralPath $Dest -Force -ErrorAction SilentlyContinue }
        $opt = [pscustomobject]@{ Target = 'WAV'; Enc = $(if ($Bits -eq 24) { 'pcm24' } else { 'pcm16' }); Ch = $Ch; Rate = $Rate; Kbps = 0 }
        Invoke-Ffmpeg -Source $Source -Dest $Dest -Options (Get-FfmpegOptions $opt $ed.Pick) -Start $ed.Start -End $ed.End
    }
    if (Test-HasVolume $Source) { [MediaConvert.Converter]::ApplyGain($Dest, [double]$script:Edits[$Source].Gain, [bool]$script:Edits[$Source].Norm) }
}

# Tells whether a file has a volume change set in Edit (normalize or a dB boost or cut).
function Test-Edited {
    param([string]$Tag)
    $e = $script:Edits[$Tag]
    if (-not $e) { return $false }
    if ($e.Kind -eq 'silence') { return $true }
    return [bool]([double]$e.Start -gt 0.0005 -or [double]$e.End -lt ([double]$e.Secs - 0.0005) -or -not $e.Left -or -not $e.Right -or [int]$e.Repeat -gt 1 -or (Test-HasVolume $Tag))
}

# Lists the output options that cannot improve this file's sound (a higher rate, stereo from mono, more bits or kbps than the original has).
function Get-QualityNotes {
    param([string]$Tag)
    $e = $script:Edits[$Tag]
    if (-not $e -or $e.Kind -eq 'silence') { return @() }
    $q = ''
    foreach ($i in $script:FileList.Items) { if ([string]$i.Tag -eq $Tag) { $q = [string]$i.SubItems[4].Text } }
    $o = Get-CurrentOptions
    $notes = @()
    if ($o.Rate -gt 0 -and [int]$e.Rate -gt 0 -and $o.Rate -gt [int]$e.Rate) { $notes += ('{0} cannot add detail the {1} original does not have.' -f (Get-RateName $o.Rate), (Get-RateName ([int]$e.Rate))) }
    if ($o.Ch -eq 2 -and [int]$e.Ch -eq 1) { $notes += 'Stereo adds nothing, the original is mono.' }
    $bits = @{ pcm8 = 8; pcm16 = 16; pcm24 = 24; pcm32 = 32; f32 = 32 }[[string]$o.Enc]
    if ($bits) {
        if ($q -match '^(\d+)-bit') { if ($bits -gt [int]$Matches[1]) { $notes += ('{0}-bit cannot improve a {1}-bit original.' -f $bits, $Matches[1]) } }
        elseif ($q -match 'kbps' -and $bits -gt 16) { $notes += 'More than 16-bit cannot bring back detail a compressed original has lost.' }
    }
    if ($script:Lossless -notcontains $o.Target -and $q -match '^(\d+) kbps') { if ($o.Kbps -gt [int]$Matches[1]) { $notes += ('{0} kbps cannot improve a {1} kbps original.' -f $o.Kbps, $Matches[1]) } }
    return $notes
}

# Returns the first quality note for the ticked files (or all files when none are ticked), with the file name, or an empty string.
function Get-MainQualityNote {
    $rows = @(Get-Included | Where-Object { -not (Test-IsSilence ([string]$_.Tag)) })
    if ($rows.Count -eq 0) { $rows = @($script:FileList.Items | Where-Object { -not (Test-IsSilence ([string]$_.Tag)) }) }
    foreach ($r in $rows) {
        $n = @(Get-QualityNotes ([string]$r.Tag))
        if ($n.Count -gt 0) { return ('{0}: {1}' -f [IO.Path]::GetFileName([string]$r.Tag), $n[0]) }
    }
    return ''
}

# Shows the file being edited and the output it will make at the top of the Edit screen, with a note when an option cannot improve the sound.
function Update-EditDetails {
    $e = $script:Edits[$script:EditPath]
    if (-not $e -or $e.Kind -eq 'silence') { return }
    $o = Get-CurrentOptions
    $srcCh = $(if ([int]$e.Ch -le 1) { 'Mono' } else { 'Stereo' })
    $srcRate = $(if ([int]$e.Rate -gt 0) { Get-RateName ([int]$e.Rate) } else { 'unknown rate' })
    $outRate = $(if ($o.Rate -eq 0) { $srcRate } else { Get-RateName $o.Rate })
    $outCh = $(if ($o.Ch -eq 0) { $srcCh } else { Get-ChannelName $o.Ch })
    if ($o.Ch -eq 1 -and [int]$e.Ch -ge 2) { $outCh = $(if ($e.Left -and $e.Right) { 'Mono (left and right mixed into one)' } elseif ($e.Left) { 'Mono (left channel only)' } else { 'Mono (right channel only)' }) }
    $enc = ([string]$script:EncCombo.Text) -replace '\s*\(default\)', ''
    $script:EditHint.Text = ('This file: {0}, {1}     Output: {2}, {3}, {4}, {5}' -f $srcRate, $srcCh, $o.Target, $outRate, $outCh, $enc)
    $notes = @(Get-QualityNotes $script:EditPath)
    $script:EditQuality.Text = $(if ($notes.Count -gt 0) { 'Note: ' + ($notes -join ' ') } else { '' })
}

# Saves the file being edited, with its trim, channel pick, volume and loop, as a new numbered file using the output options from the main screen.
function Save-Clip {
    $src = $script:EditPath
    if (-not $src -or (Test-IsSilence $src)) { return }
    Stop-Preview
    $opt = Get-CurrentOptions
    if ((Test-NeedsFfmpeg) -and -not $script:Ffmpeg) {
        $script:EditSaved.ForeColor = $script:Amber; $script:EditSaved.Text = 'These output settings need ffmpeg. Install it from Settings.'
        return
    }
    $ext = '.' + $opt.Target.ToLower()
    $tmp = $null
    try {
        $dir = [IO.Path]::GetDirectoryName($src)
        $custom = [string]$script:Config.OutputFolder
        if ($custom) {
            if (-not (Test-Path -LiteralPath $custom)) { [void](New-Item -ItemType Directory -Path $custom -Force) }
            $dir = $custom
        }
        $base = [IO.Path]::GetFileNameWithoutExtension($src)
        $n = 1
        do { $out = Join-Path $dir ('{0} (clip {1}){2}' -f $base, $n, $ext); $n++ } while (Test-Path -LiteralPath $out)
        $tmp = $out + '.part'
        $script:EditSaved.ForeColor = $script:Text; $script:EditSaved.Text = 'Saving...'
        [System.Windows.Forms.Application]::DoEvents()
        if ([int]$script:Edits[$src].Repeat -gt 1 -or (Test-HasVolume $src)) { Convert-Joined -Paths @($src) -Temp $tmp -Opt $opt }
        else { [void](Convert-OneFile -Source $src -Temp $tmp -Opt $opt -Callback ([Action[double]]{ param($p) })) }
        Move-Item -LiteralPath $tmp -Destination $out -Force
        $size = (Get-Item -LiteralPath $out).Length
        $sizeText = $(if ($size -ge 1MB) { '{0:N1} MB' -f ($size / 1MB) } else { '{0:N0} KB' -f ($size / 1KB) })
        $script:Outputs[$src] = $out
        $over = ($script:UseCaseId -in 'phone', 'teams16') -and $opt.Target -eq 'WAV' -and $size -gt $script:TeamsLimitBytes
        $script:EditSaved.ForeColor = $(if ($over) { $script:Amber } else { $script:Green })
        $script:EditSaved.Text = ('Saved {0} ({1}){2}' -f [IO.Path]::GetFileName($out), $sizeText, $(if ($over) { ', over the 5 MB Teams limit' } else { '' }))
        Write-Log ('Saved clip {0} -> {1}' -f $src, $out)
    } catch {
        if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        $script:EditSaved.ForeColor = $script:Red; $script:EditSaved.Text = 'Could not save: ' + $_.Exception.Message
        Write-Log ('Save clip failed: ' + $_.Exception.Message)
    }
}

# Sets each waiting row to Ready (a straight convert) or Edited (trims, channel pick, volume, loop or gap).
function Update-ReadyStatuses {
    foreach ($i in $script:FileList.Items) {
        $cur = $i.SubItems[7].Text
        if ($cur -notlike 'Ready*' -and $cur -notlike 'Edited*') { continue }
        if (Test-Edited ([string]$i.Tag)) { $i.SubItems[7].Text = 'Edited'; $i.ForeColor = $script:Text }
        else { $i.SubItems[7].Text = 'Ready'; $i.ForeColor = $script:Muted }
    }
}

function Test-HasVolume {
    param([string]$Path)
    $e = $script:Edits[$Path]
    return ($e -and ($e.Norm -or [math]::Abs([double]$e.Gain) -gt 0.01))
}

# Joins every file in the list, in order, into one file using the chosen options; each file keeps its own trim and channel choice.
function Convert-Joined {
    param([string[]]$Paths, [string]$Temp, $Opt)
    $first = $script:Edits[$Paths[0]]
    $rate = $Opt.Rate
    if ($rate -le 0) { $rate = $(if ($first -and $first.Rate -gt 0) { [int]$first.Rate } else { 44100 }) }
    $ch = $Opt.Ch
    if ($ch -le 0) {
        $ch = 1
        foreach ($p in $Paths) { $e = $script:Edits[$p]; if ($e -and $e.Ch -ge 2 -and (Get-EditParams $p).Pick -eq 0) { $ch = 2 } }
    }
    $bits = $(if ($Opt.Enc -in 'pcm24', 'pcm32') { 24 } else { 16 })
    $parts = @()
    $joinList = @()
    $joined = Join-Path $env:TEMP ('mc-joined-{0}.wav' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        foreach ($p in $Paths) {
            $seg = Join-Path $env:TEMP ('mc-seg-{0}.wav' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
            $parts += $seg
            Convert-Piece -Source $p -Dest $seg -Rate $rate -Ch $ch -Bits $bits
            $times = Get-ClipRepeat $p
            for ($k = 0; $k -lt $times; $k++) { $joinList += $seg }
        }
        if (Test-JoinMode) {
            $pass = @($joinList)
            for ($r = 1; $r -lt [math]::Max(1, [int]$script:JoinRepeat); $r++) { $joinList += $pass }
        }
        [MediaConvert.Converter]::JoinWavs([string[]]$joinList, $joined)
        $direct = ($Opt.Target -eq 'WAV') -and (($Opt.Enc -eq 'pcm16' -and $bits -eq 16) -or ($Opt.Enc -eq 'pcm24' -and $bits -eq 24))
        if ($direct) {
            Move-Item -LiteralPath $joined -Destination $Temp -Force
        } else {
            if (-not $script:Ffmpeg) { throw 'This output needs ffmpeg, install it from Settings' }
            $enc = [pscustomobject]@{ Target = $Opt.Target; Enc = $Opt.Enc; Ch = 0; Rate = 0; Kbps = $Opt.Kbps }
            Invoke-Ffmpeg -Source $joined -Dest $Temp -Options (Get-FfmpegOptions $enc)
        }
    } finally {
        foreach ($f in $parts + $joined) { if ($f -and (Test-Path -LiteralPath $f)) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue } }
    }
}

# Joins all files in the list into one output file named after the first file.
function Invoke-JoinAll {
    Stop-CloseCountdown
    $script:Busy = $true
    Update-MainState
    $opt = Get-CurrentOptions
    $ext = '.' + $opt.Target.ToLower()
    $paths = @(Get-Included | ForEach-Object { [string]$_.Tag })
    $named = @($paths | Where-Object { -not (Test-IsSilence $_) })[0]
    $dir = [IO.Path]::GetDirectoryName($named)
    $pseudo = Join-Path $dir (([IO.Path]::GetFileNameWithoutExtension($named)) + ' (joined).src')
    $script:StatusLabel.ForeColor = $script:Text
    $script:StatusLabel.Text = 'Joining...'
    foreach ($i in (Get-Included)) { Set-RowStatus $i 'Joining...' $script:Text }
    $script:Progress.Style = 'Marquee'
    $tmp = $null
    try {
        $out = Resolve-OutputPath -Source $pseudo -Extension $ext
        if (-not $out) {
            foreach ($i in (Get-Included)) { Set-RowStatus $i 'Skipped' $script:Muted }
            $script:StatusLabel.Text = 'Nothing to convert.'
        } else {
            $tmp = $out + '.part'
            Convert-Joined -Paths $paths -Temp $tmp -Opt $opt
            Move-Item -LiteralPath $tmp -Destination $out -Force
            $size = (Get-Item -LiteralPath $out).Length
            $sizeText = $(if ($size -ge 1MB) { '{0:N1} MB' -f ($size / 1MB) } else { '{0:N0} KB' -f ($size / 1KB) })
            $teams = ($script:UseCaseId -in 'phone', 'teams16') -and $opt.Target -eq 'WAV' -and $size -gt $script:TeamsLimitBytes
            foreach ($i in (Get-Included)) {
                Set-RowStatus $i $(if ($teams) { 'Over 5 MB limit' } else { 'Joined' }) $(if ($teams) { $script:Amber } else { $script:Green }) ('Joined into ' + $out)
                $script:Outputs[[string]$i.Tag] = $out
            }
            Write-Log ('Joined {0} files -> {1}' -f $paths.Count, $out)
            $msg = 'Complete - {0} files joined into {1} ({2})' -f $paths.Count, [IO.Path]::GetFileName($out), $sizeText
            if ($teams) { $msg += ', over the 5 MB Teams limit' }
            $script:StatusLabel.Text = $msg
            $script:StatusLabel.ForeColor = $(if ($teams) { $script:Amber } else { $script:Green })
            if ($script:Config.CloseEnabled -and -not $teams) { Start-CloseCountdown $msg }
        }
    } catch {
        if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        foreach ($i in (Get-Included)) { Set-RowStatus $i 'Failed' $script:Red ($_.Exception.Message + '. The originals are untouched.') }
        $script:StatusLabel.Text = 'Join failed: ' + $_.Exception.Message
        $script:StatusLabel.ForeColor = $script:Red
        Write-Log ('Join failed: ' + $_.Exception.Message)
    }
    $script:Progress.Style = 'Continuous'
    $script:Progress.Value = 0
    $script:Busy = $false
    Update-MainState
}

# Reads the waveform of a file as min and max values per column; Windows reads it, ffmpeg is the fallback. Returns $null when neither can.
function Get-WaveData {
    param([string]$Path)
    $cols = 608
    $ch = 0; $secs = 0.0
    $peaks = $null
    try {
        $peaks = [MediaConvert.Converter]::Peaks($Path, $cols, [ref]$ch, [ref]$secs)
    } catch {
        if ($script:Ffmpeg) {
            $tmp = Join-Path $env:TEMP ('mc-wave-{0}.wav' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
            try {
                $want = [math]::Min(2, [math]::Max(1, [int]$script:Edits[$Path].Ch))
                if ($script:Edits[$Path].Ch -le 0) { $want = 2 }
                Invoke-Ffmpeg -Source $Path -Dest $tmp -Options @('-ac', [string]$want, '-ar', '8000', '-c:a', 'pcm_s16le', '-f', 'wav')
                $ch = 0; $secs = 0.0
                $peaks = [MediaConvert.Converter]::Peaks($tmp, $cols, [ref]$ch, [ref]$secs)
            } catch { $peaks = $null }
            finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
        }
    }
    if (-not $peaks) { return $null }
    return @{ Peaks = $peaks; Ch = [int]$ch; Cols = $cols; Secs = [double]$secs }
}

# Draws the time ruler, the waveform lanes (cached as a picture so dragging stays smooth), the dimmed parts outside the chosen start and stop, the time tags on both markers, and the play position.
function Write-Waveform {
    param($G, [int]$W, [int]$H)
    $G.Clear([Drawing.Color]::White)
    $wave = $script:Wave
    $e = $script:Edits[$script:EditPath]
    if (-not $wave -or -not $e) {
        $G.DrawString('No waveform for this file. It can still be converted whole.', $script:FontSmall, (New-Object Drawing.SolidBrush($script:Muted)), 12, 12)
        return
    }
    $top = 20
    $key = '{0}|{1}|{2}|{3}|{4}' -f $script:EditPath, $e.Left, $e.Right, $W, $H
    if ($script:WaveBmpKey -ne $key) {
        if ($script:WaveBmp) { $script:WaveBmp.Dispose() }
        $script:WaveBmp = New-Object Drawing.Bitmap($W, $H)
        $B = [Drawing.Graphics]::FromImage($script:WaveBmp)
        $B.Clear([Drawing.Color]::White)
        $lanes = $wave.Ch
        $laneH = [int](($H - $top) / $lanes)
        $colW = $W / [double]$wave.Cols
        for ($c = 0; $c -lt $lanes; $c++) {
            $mid = $top + $c * $laneH + [int]($laneH / 2)
            $on = $(if ($lanes -eq 1) { $true } elseif ($c -eq 0) { $e.Left } else { $e.Right })
            $pen = New-Object Drawing.Pen($(if ($on) { $script:Accent } else { [Drawing.Color]::FromArgb(190, 195, 202) }), 1)
            $B.DrawLine((New-Object Drawing.Pen([Drawing.Color]::FromArgb(225, 228, 233), 1)), 0, $mid, $W, $mid)
            for ($i = 0; $i -lt $wave.Cols; $i++) {
                $idx = ($c * $wave.Cols + $i) * 2
                $y1 = $mid - [int]($wave.Peaks[$idx + 1] * $laneH / 2 * 0.95)
                $y2 = $mid - [int]($wave.Peaks[$idx] * $laneH / 2 * 0.95)
                if ($y2 -le $y1) { $y2 = $y1 + 1 }
                $x = [int]($i * $colW)
                $B.DrawLine($pen, $x, $y1, $x, $y2)
            }
            if ($c -gt 0) { $B.DrawLine((New-Object Drawing.Pen([Drawing.Color]::FromArgb(200, 205, 212), 1)), 0, $top + $c * $laneH, $W, $top + $c * $laneH) }
        }
        $B.Dispose()
        $script:WaveBmpKey = $key
    }
    $G.DrawImageUnscaled($script:WaveBmp, 0, 0)
    if ($e.Secs -le 0) { return }

    # time ruler: a tick every "step" seconds, wide enough apart to read, and the total length at the right end
    $textBrush = New-Object Drawing.SolidBrush($script:Muted)
    $tickPen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(170, 176, 186), 1)
    $G.FillRectangle((New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(246, 247, 250))), 0, 0, $W, ($top - 2))
    $step = 60.0
    foreach ($cand in 0.05, 0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300) { if ($cand * $W / $e.Secs -ge 64) { $step = $cand; break } }
    for ($t = 0.0; $t -le $e.Secs; $t += $step) {
        $tx = [int]($t / $e.Secs * ($W - 1))
        $G.DrawLine($tickPen, $tx, 12, $tx, ($top - 2))
        if ($tx -lt ($W - 70)) { $G.DrawString(('{0:0.###} s' -f $t), $script:FontSmall, $textBrush, ($tx + 2), 0) }
    }
    $endText = '{0:0.000} s' -f $e.Secs
    $sz = $G.MeasureString($endText, $script:FontSmall)
    $G.DrawString($endText, $script:FontSmall, (New-Object Drawing.SolidBrush($script:Text)), ($W - $sz.Width - 2), 0)

    $x0 = [int]($e.Start / $e.Secs * $W); $x1 = [int]($e.End / $e.Secs * $W)
    $shade = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(150, 231, 234, 239))
    if ($x0 -gt 0) { $G.FillRectangle($shade, 0, $top, $x0, ($H - $top)) }
    if ($x1 -lt $W) { $G.FillRectangle($shade, $x1, $top, $W - $x1, ($H - $top)) }
    $G.DrawLine((New-Object Drawing.Pen($script:Green, 2)), $x0, 0, $x0, $H)
    $x1c = [math]::Min($W - 1, $x1)
    $G.DrawLine((New-Object Drawing.Pen($script:Red, 2)), $x1c, 0, $x1c, $H)

    # exact time tags on the two markers
    $tagBack = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(235, 255, 255, 255))
    $sTxt = Format-Time $e.Start; $eTxt = Format-Time $e.End
    $sSz = $G.MeasureString($sTxt, $script:FontSmall); $eSz = $G.MeasureString($eTxt, $script:FontSmall)
    $sx = [math]::Min($W - $sSz.Width - 2, $x0 + 4)
    $ex = [math]::Max(2, $x1c - $eSz.Width - 4)
    if ($ex -lt $sx + $sSz.Width + 4) { $ex = [math]::Min($W - $eSz.Width - 2, $sx + $sSz.Width + 4) }
    $G.FillRectangle($tagBack, $sx, ($H - 18), $sSz.Width, 16); $G.DrawString($sTxt, $script:FontSmall, (New-Object Drawing.SolidBrush($script:Green)), $sx, ($H - 19))
    $G.FillRectangle($tagBack, $ex, ($H - 18), $eSz.Width, 16); $G.DrawString($eTxt, $script:FontSmall, (New-Object Drawing.SolidBrush($script:Red)), $ex, ($H - 19))

    if ($script:PlayWatch -and $script:PlayWatch.IsRunning) {
        $t = $script:PlayBase + $script:PlayWatch.Elapsed.TotalSeconds
        if ($e.Repeat -gt 1 -and $e.End -gt $e.Start) { $t = $t % ($e.End - $e.Start) }
        $px = [int](($e.Start + $t) / $e.Secs * $W)
        $G.DrawLine((New-Object Drawing.Pen($script:Text, 2)), $px, 0, $px, $H)
    }
    if ($script:CueDrag -or (-not (Test-Playing) -and $script:Cue -gt 0)) {
        Write-Cue $G ([int](($e.Start + [math]::Min($script:Cue, $e.End - $e.Start)) / $e.Secs * $W)) $H
    }
}

# Refreshes the time labels and the length summary, and redraws the waveform and bars straight away so dragging feels instant.
function Update-EditView {
    $e = $script:Edits[$script:EditPath]
    if (-not $e) { return }
    $script:StartTime.Text = Format-Time $e.Start
    $script:EndTime.Text = Format-Time $e.End
    $rep = Get-ClipRepeat $script:EditPath
    $text = 'Output from this file: ' + (Format-Time (($e.End - $e.Start) * $rep))
    if ($script:Strip.Visible) {
        $sum = 0.0
        foreach ($i in (Get-Included)) { $sum += Get-ItemSeconds ([string]$i.Tag) }
        $loops = [math]::Max(1, [int]$script:JoinRepeat)
        $text += '   Joined total: ' + (Format-Time ($sum * $loops)) + $(if ($loops -gt 1) { ' (looped x' + $loops + ')' } else { '' })
        if ($script:GapPath -and $script:Edits[$script:GapPath]) { $text += '   Selected gap: ' + (Format-Time $script:Edits[$script:GapPath].Secs) }
    }
    $script:EditLength.Text = $text
    Update-EditDetails
    $script:WavePanel.Invalidate(); $script:RangeBar.Invalidate()
    if ($script:Strip.Visible) { $script:Strip.Invalidate() }
    $script:WavePanel.Update(); $script:RangeBar.Update()
}

# Finds the slider position (0 to 36 for -18 to +18 dB in 1 dB steps) nearest to a gain.
function Get-VolumeStep {
    param([double]$Gain)
    return [int]([math]::Max(0.0, [math]::Min(36.0, [math]::Round($Gain) + 18.0)))
}

# Shows the exact volume change beside the slider, since a matched clip can sit between the slider steps.
function Set-VolumeLabel {
    param([double]$Gain)
    $script:VolumeLabel.Text = $(if ([math]::Abs($Gain) -lt 0.05) { 'Original' } else { '{0:+0.#;-0.#} dB' -f $Gain })
}
# Lists the list positions where a pause can go: one slot before the first clip and one after each clip, none next to an existing pause.
function Get-FreePauseSlots {
    param([string[]]$Tags)
    for ($s = 0; $s -le $Tags.Count; $s++) {
        if (($s -eq 0 -or -not (Test-IsSilence $Tags[$s - 1])) -and ($s -eq $Tags.Count -or -not (Test-IsSilence $Tags[$s]))) { $s }
    }
}

# Enables the pause - and + buttons: - needs a pause to remove, + needs a free slot (before the first clip and after each clip, one pause per slot).
function Update-PauseButtons {
    $tags = @(Get-Included | ForEach-Object { [string]$_.Tag })
    $pauses = @($tags | Where-Object { Test-IsSilence $_ }).Count
    $script:RemoveSilence.Enabled = ($pauses -gt 0)
    $script:AddSilence.Enabled = (@(Get-FreePauseSlots $tags).Count -gt 0)
}

# Draws a rounded grip handle centred on X so the trim markers are easy to see and grab.
function Write-Handle {
    param($G, [int]$X, [int]$Y, [int]$W, [int]$H, $Color)
    $gp = New-Object Drawing.Drawing2D.GraphicsPath
    $gp.AddArc($X, $Y, $W, $W, 180, 90); $gp.AddArc($X, $Y, $W, $W, 270, 90)
    $gp.AddArc($X, ($Y + $H - $W), $W, $W, 0, 90); $gp.AddArc($X, ($Y + $H - $W), $W, $W, 90, 90)
    $gp.CloseFigure()
    $old = $G.SmoothingMode; $G.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $G.FillPath((New-Object Drawing.SolidBrush($Color)), $gp)
    $G.DrawPath((New-Object Drawing.Pen([Drawing.Color]::White, 1.5)), $gp)
    $cx = $X + [int]($W / 2); $cy = $Y + [int]($H / 2)
    $G.DrawLine((New-Object Drawing.Pen([Drawing.Color]::White, 1.5)), $cx, ($cy - 4), $cx, ($cy + 4))
    $G.SmoothingMode = $old
    $gp.Dispose()
}
# Opens the editor for a file: loads its waveform and sets the sliders and channel boxes from its saved choices.
function Open-Editor {
    param([string]$Path)
    if (-not $Path) { return }
    if (Test-IsSilence $Path) {
        # a gap is only highlighted on the timeline; the controls stay on the last clip
        $script:GapPath = $Path
        $keep = $script:EditPath
        if (-not $keep -or (Test-IsSilence $keep) -or -not $script:Edits[$keep]) {
            $first = @(Get-Included | Where-Object { -not (Test-IsSilence ([string]$_.Tag)) } | Select-Object -First 1)
            if ($first.Count -eq 0) { return }
            $keep = [string]$first[0].Tag
        }
        $Path = $keep
    } else { $script:GapPath = '' }
    $e = $script:Edits[$Path]
    if (-not $e) { return }
    $multi = (Test-JoinMode)
    $script:Strip.Visible = $multi; $script:EditHint.Visible = $true; $script:EditQuality.Visible = $true
    $script:SaveClip.Visible = $true; $script:EditSaved.Text = ''
    $script:ChkLeft.Top = $(if ($multi) { 117 } else { 105 }); $script:ChkRight.Top = $(if ($multi) { 174 } else { 170 })
    $script:WaveCard.Visible = -not $multi
    $script:AddSilence.Visible = $multi; $script:MatchVol.Visible = $multi; $script:RemoveSilence.Visible = $multi; $script:PauseLabel.Visible = $multi
    Update-PauseButtons
    if ($multi) { Initialize-StripWaves }
    if (-not $multi -and $script:EditPath -ne $Path) { $script:Cue = 0.0 }
    $script:EditPath = $Path
    foreach ($i in $script:FileList.Items) { $i.Selected = ([string]$i.Tag -eq $Path) }
    if ($multi) {
        $script:EditUpdating = $true
        $script:LoopOut.Checked = ([int]$script:JoinRepeat -gt 1); $script:RepeatBox.Enabled = $script:LoopOut.Checked
        $script:RepeatBox.Value = [math]::Max(2, [math]::Min(99, [int]$script:JoinRepeat))
        $script:EditUpdating = $false
    }
    $script:LoopOut.Enabled = $true
    $script:EditTitle.Text = [IO.Path]::GetFileName($Path)
    $script:EditUpdating = $true
    $script:VolumeBox.Value = (Get-VolumeStep ([double]$e.Gain)); Set-VolumeLabel ([double]$e.Gain)
    $script:EditUpdating = $false
    [Windows.Forms.Cursor]::Current = [Windows.Forms.Cursors]::WaitCursor
    $script:Wave = Get-CachedWave $Path
    [Windows.Forms.Cursor]::Current = [Windows.Forms.Cursors]::Default
    if ($script:Wave) {
        if ($e.Secs -le 0) { $e.Secs = $script:Wave.Secs; $e.End = $script:Wave.Secs }
        $e.Ch = [math]::Max([int]$e.Ch, $script:Wave.Ch)
    }
    $script:EditUpdating = $true
    $ok = ($e.Secs -gt 0)
    if (-not $multi) { $script:LoopOut.Checked = ([int]$e.Repeat -gt 1); $script:RepeatBox.Enabled = $script:LoopOut.Checked; $script:RepeatBox.Value = [math]::Max(2, [math]::Min(99, [int]$e.Repeat)) }
    $script:ChkLeft.Checked = [bool]$e.Left; $script:ChkRight.Checked = [bool]$e.Right
    $stereo = ($e.Ch -ge 2)
    $script:ChkLeft.Visible = $stereo; $script:ChkRight.Visible = $stereo
    foreach ($c in $script:RangeBar, $script:NudgeBox, $script:StartMinus, $script:StartPlus, $script:EndMinus, $script:EndPlus, $script:PlayButton) { $c.Enabled = $ok }
    $script:EditUpdating = $false
    Update-GapBox
    Update-EditView
    Show-Screen 'Edit'
}

# Shows the length box for the selected gap in the top bar, or hides it when no gap is selected.
function Update-GapBox {
    $g = $script:GapPath
    $show = [bool]($g -and $script:Edits[$g] -and (Test-JoinMode))
    $script:SilenceBox.Visible = $show; $script:GapLenLabel.Visible = $show
    if ($show) {
        $script:EditUpdating = $true
        $script:SilenceBox.Value = [decimal](Get-Rounded ([math]::Min(120.0, [math]::Max(0.01, [double]$script:Edits[$g].Secs))) 3)
        $script:EditUpdating = $false
    }
}

# Plays the chosen part and channels of the file being edited, so the trim can be checked by ear.
function Start-Preview {
    $e = $script:Edits[$script:EditPath]
    if (-not $e) { return }
    if ($script:Strip.Visible) { Start-MainPreview -Frac (Get-CueFraction); if ($script:Player) { Set-PlayLook $script:PlayButton $true }; return }
    Stop-Preview
    $ed = Get-EditParams $script:EditPath
    $tmp = Join-Path $env:TEMP ('mc-preview-{0}.wav' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        $ch = $(if ($ed.Pick -gt 0) { 1 } else { [math]::Min(2, [math]::Max(1, [int]$e.Ch)) })
        Convert-Segment -Source $script:EditPath -Dest $tmp -Rate 44100 -Ch $ch -Bits 16
        $bytes = [IO.File]::ReadAllBytes($tmp)
        $times = $(if ($e.Repeat -gt 1) { [int]$e.Repeat } else { 1 })
        if ($times -gt 1) {
            $at = 12
            while ($at + 8 -le $bytes.Length -and [Text.Encoding]::ASCII.GetString($bytes, $at, 4) -ne 'data') { $at += 8 + [BitConverter]::ToInt32($bytes, $at + 4) }
            $dataStart = $at + 8
            $pcm = $bytes.Length - $dataStart
            $all = New-Object byte[] ($dataStart + $pcm * $times)
            [Array]::Copy($bytes, 0, $all, 0, $dataStart)
            for ($i = 0; $i -lt $times; $i++) { [Array]::Copy($bytes, $dataStart, $all, $dataStart + $i * $pcm, $pcm) }
            [BitConverter]::GetBytes([int]($all.Length - 8)).CopyTo($all, 4)
            [BitConverter]::GetBytes([int]($pcm * $times)).CopyTo($all, $at + 4)
            $bytes = $all
        }
    } catch {
        $script:EditLength.Text = 'Could not play this file: ' + $_.Exception.Message
        return
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
    $script:PlayBase = [math]::Max(0.0, [math]::Min([double]$script:Cue, ($e.End - $e.Start) - 0.02))
    $bytes = Get-WavFrom $bytes $script:PlayBase
    $script:Player = New-Object Media.SoundPlayer((New-Object IO.MemoryStream(, $bytes)))
    $script:Player.Load()
    $script:Player.Play()
    $script:PlayWatch = [Diagnostics.Stopwatch]::StartNew()
    $script:PlayLength = ($e.End - $e.Start) * $(if ($e.Repeat -gt 1) { [int]$e.Repeat } else { 1 })
    $script:PlayTimer.Start()
    Set-PlayLook $script:PlayButton $true
}

# Stops the preview and clears the play position.
function Stop-Preview {
    if ($script:PlayTimer) { $script:PlayTimer.Stop() }
    if ($script:Player) { try { $script:Player.Stop() } catch { }; $script:Player = $null }
    if ($script:PlayWatch) { $script:PlayWatch.Stop() }
    if ($script:PlayButton) { Set-PlayLook $script:PlayButton $false }
    if ($script:MainPlay) { Set-PlayLook $script:MainPlay $false }
    if ($script:WavePanel) { $script:WavePanel.Invalidate() }
}

# Moves a start or stop point by the chosen nudge (ms), keeping the points apart and inside the file.
function Move-TrimPoint {
    param([ValidateSet('Start', 'End')][string]$Which, [int]$Direction)
    $e = $script:Edits[$script:EditPath]
    $ms = [double]$script:NudgeSteps[[math]::Max(0, $script:NudgeBox.SelectedIndex)]
    $step = $Direction * $ms / 1000.0
    if ($Which -eq 'Start') { $e.Start = [math]::Max(0.0, [math]::Min($e.End - 0.01, $e.Start + $step)) }
    else { $e.End = [math]::Min($e.Secs, [math]::Max($e.Start + 0.01, $e.End + $step)) }
    Stop-Preview
    Update-EditView
}

# Moves the grabbed start or stop marker to the mouse position (x pixels across a control w pixels wide), in 10 ms steps.
function Move-TrimToX {
    param([int]$X, [int]$W)
    $e = $script:Edits[$script:EditPath]
    if (-not $e -or $e.Secs -le 0 -or $W -le 0) { return }
    $t = Get-Rounded ([math]::Max(0, [math]::Min($W, $X)) / [double]$W * $e.Secs) 2
    if ($script:DragWhich -eq 'Start') { $e.Start = [math]::Max(0.0, [math]::Min($e.End - 0.01, $t)) }
    else { $e.End = [math]::Min($e.Secs, [math]::Max($e.Start + 0.01, $t)) }
    Update-EditView
}

# Draws the start/stop bar under the waveform: a track, the chosen range, and a green start and red stop handle.
function Write-RangeBar {
    param($G, [int]$W, [int]$H)
    $G.Clear([Drawing.Color]::White)
    $e = $script:Edits[$script:EditPath]
    $mid = [int]($H / 2)
    $G.FillRectangle((New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(215, 219, 226))), 0, $mid - 3, $W, 6)
    if (-not $e -or $e.Secs -le 0) { return }
    $x0 = [int]($e.Start / $e.Secs * ($W - 1)); $x1 = [int]($e.End / $e.Secs * ($W - 1))
    $G.FillRectangle((New-Object Drawing.SolidBrush($script:Accent)), $x0, $mid - 3, [math]::Max(1, $x1 - $x0), 6)
    Write-Handle $G ([math]::Max(0, $x0 - 5)) ($mid - 11) 10 22 $script:Green
    Write-Handle $G ([math]::Min($W - 10, $x1 - 5)) ($mid - 11) 10 22 $script:Red
}

# Returns a copy of a PCM WAV (as bytes) that starts the given number of seconds in, with a valid header.
function Get-WavFrom {
    param([byte[]]$Bytes, [double]$Seconds)
    if ($Seconds -le 0.001) { return $Bytes }
    $at = 12
    while ($at + 8 -le $Bytes.Length -and [Text.Encoding]::ASCII.GetString($Bytes, $at, 4) -ne 'data') { $at += 8 + [BitConverter]::ToInt32($Bytes, $at + 4) }
    $dataStart = $at + 8
    $channels = [int][BitConverter]::ToInt16($Bytes, 22); $rate = [BitConverter]::ToInt32($Bytes, 24); $bits = [int][BitConverter]::ToInt16($Bytes, 34)
    $block = [math]::Max(1, [int]($channels * $bits / 8))
    $skip = [int]([math]::Floor($Seconds * $rate) * $block)
    $pcm = $Bytes.Length - $dataStart
    if ($skip -ge $pcm -or $skip -lt 0) { return $Bytes }
    $out = New-Object byte[] ($dataStart + $pcm - $skip)
    [Array]::Copy($Bytes, 0, $out, 0, $dataStart)
    [Array]::Copy($Bytes, $dataStart + $skip, $out, $dataStart, $pcm - $skip)
    [BitConverter]::GetBytes([int]($out.Length - 8)).CopyTo($out, 4)
    [BitConverter]::GetBytes([int]($pcm - $skip)).CopyTo($out, $at + 4)
    return $out
}

# Draws the chosen play position: a dark line with a small flag at the top.
function Write-Cue {
    param($G, [int]$X, [int]$H)
    $G.DrawLine((New-Object Drawing.Pen($script:Text, 2)), $X, 0, $X, $H)
    $tri = [Drawing.Point[]]@((New-Object Drawing.Point(($X - 5), 0)), (New-Object Drawing.Point(($X + 5), 0)), (New-Object Drawing.Point($X, 8)))
    $G.FillPolygon((New-Object Drawing.SolidBrush($script:Text)), $tri)
}

# Sets the play position from a click on the single-file waveform (seconds into the trimmed output).
function Set-CueFromX {
    param([int]$X, [int]$W)
    $e = $script:Edits[$script:EditPath]
    if (-not $e -or $e.Secs -le 0 -or $W -le 0) { return }
    $len = $e.End - $e.Start
    $ft = [math]::Max(0, [math]::Min($W, $X)) / [double]$W * $e.Secs
    $script:Cue = Get-Rounded ([math]::Max(0.0, [math]::Min($len, $ft - $e.Start))) 3
    $script:WavePanel.Invalidate()
}

# Sets the play position from a click on the joined timeline (seconds into the whole joined track).
function Set-StripCue {
    param([int]$X)
    if ($script:StripRects.Count -eq 0) { return }
    $sumD = 0.0; foreach ($dd in $script:StripDurs) { $sumD += $dd }
    $r0 = $script:StripRects[0][0]; $rn = $script:StripRects[$script:StripRects.Count - 1][1]
    $script:Cue = Get-Rounded ([math]::Max(0.0, [math]::Min($sumD, ($X - $r0) / [math]::Max(1.0, $rn - $r0) * $sumD))) 3
    $script:Strip.Invalidate()
}

# Returns the play position on the joined timeline as a fraction of the whole (0 to 1).
function Get-CueFraction {
    $sumD = 0.0; foreach ($dd in $script:StripDurs) { $sumD += $dd }
    if ($sumD -le 0) { return 0.0 }
    return [math]::Min(1.0, $script:Cue / $sumD)
}

# True while a preview is playing.
function Test-Playing {
    return [bool]($script:PlayWatch -and $script:PlayWatch.IsRunning)
}
# Plays the output as it will be saved: the selected file (or all files when joining), with trims, channel picks and loop counts, at the chosen rate and channels.
function Start-MainPreview {
    param([double]$Frac = 0.0)
    $items = @(Get-Included)
    if ($items.Count -eq 0) { $items = @($script:FileList.Items) }
    if ($items.Count -eq 0) { return }
    $paths = @($items | ForEach-Object { [string]$_.Tag })
    if (-not (Test-JoinMode)) {
        $sel = @($script:FileList.SelectedItems)
        $paths = @($(if ($sel.Count -gt 0) { [string]$sel[0].Tag } else { $paths[0] }))
    }
    if (-not (Test-JoinMode) -and (Test-IsSilence $paths[0])) { $paths = @($items | Where-Object { -not (Test-IsSilence ([string]$_.Tag)) } | Select-Object -First 1 | ForEach-Object { [string]$_.Tag }) }
    Stop-Preview
    $opt = Get-CurrentOptions
    $rate = $opt.Rate
    if ($rate -le 0) { $rate = $(if ($script:Edits[$paths[0]].Rate -gt 0) { [int]$script:Edits[$paths[0]].Rate } else { 44100 }) }
    $ch = $opt.Ch
    if ($ch -le 0) { $ch = 1; foreach ($q in $paths) { $e = $script:Edits[$q]; if ($e.Ch -ge 2 -and (Get-EditParams $q).Pick -eq 0) { $ch = 2 } } }
    $parts = @(); $list = @(); $segs = @()
    $joined = Join-Path $env:TEMP ('mc-play-{0}.wav' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
    $secs = 0.0
    $script:StatusLabel.ForeColor = $script:Text; $script:StatusLabel.Text = 'Preparing preview...'
    [Windows.Forms.Application]::DoEvents()
    try {
        foreach ($q in $paths) {
            $seg = Join-Path $env:TEMP ('mc-seg-{0}.wav' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
            $parts += $seg
            Convert-Piece -Source $q -Dest $seg -Rate $rate -Ch $ch -Bits 16
            $segSecs = ((Get-Item -LiteralPath $seg).Length - 44) / [double]($rate * $ch * 2)
            $times = Get-ClipRepeat $q
            $segs += , @{ Tag = $q; Secs = $segSecs * $times }
            for ($k = 0; $k -lt $times; $k++) { $list += $seg }
        }
        $reps = $(if (Test-JoinMode) { [math]::Max(1, [int]$script:JoinRepeat) } else { 1 })
        $pass = @($list)
        for ($r = 1; $r -lt $reps; $r++) { $list += $pass }
        [MediaConvert.Converter]::JoinWavs([string[]]$list, $joined)
        $bytes = [IO.File]::ReadAllBytes($joined)
        $secs = ($bytes.Length - 44) / [double]($rate * $ch * 2)
        $script:PlaySegs = $segs
        $script:PlayPass = $(if ($reps -gt 1) { $secs / $reps } else { 0.0 })
    } catch {
        $script:StatusLabel.ForeColor = $script:Red; $script:StatusLabel.Text = 'Could not play: ' + $_.Exception.Message
        return
    } finally {
        foreach ($f in $parts + $joined) { if ($f -and (Test-Path -LiteralPath $f)) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue } }
    }
    $script:StatusLabel.Text = ''
    $script:PlayBase = 0.0
    if ($Frac -gt 0.0005 -and $Frac -lt 0.999) { $script:PlayBase = $Frac * $(if ($script:PlayPass -gt 0) { $script:PlayPass } else { $secs }); $bytes = Get-WavFrom $bytes $script:PlayBase }
    $script:Player = New-Object Media.SoundPlayer((New-Object IO.MemoryStream(, $bytes)))
    $script:Player.Load()
    $script:Player.Play()
    $script:PlayWatch = [Diagnostics.Stopwatch]::StartNew()
    $script:PlayLength = $secs
    $script:PlayTimer.Start()
    Set-PlayLook $script:MainPlay $true
}

# Shows the trimmed length in the file's Length column after editing, marked with a star.
function Update-RowAfterEdit {
    if (Test-IsSilence $script:EditPath) { return }
    $e = $script:Edits[$script:EditPath]
    foreach ($i in $script:FileList.Items) {
        if ([string]$i.Tag -eq $script:EditPath -and $e.Secs -gt 0) {
            $ed = Get-EditParams $script:EditPath
            $full = ($ed.Start -le 0 -and $ed.End -le 0 -and $ed.Pick -eq 0 -and [int]$e.Repeat -le 1 -and -not (Test-HasVolume $script:EditPath))
            $len = [timespan]::FromSeconds([math]::Round($e.End - $e.Start)).ToString('m\:ss')
            $i.SubItems[5].Text = $(if ($full) { $len } else { $len + '*' })
            $i.ToolTipText = $(if ($full) { '' } else { '* trimmed or one channel, set in Edit' })
        }
    }
}

# Starts the "Complete" countdown that closes the window; any click cancels it.
function Start-CloseCountdown {
    param([string]$Message)
    $script:CountdownBase = $Message
    $script:CountdownLeft = [int]$script:Config.CloseSeconds
    $script:CountdownTimer.Start()
}

# Stops the countdown and puts the plain Complete text back.
function Stop-CloseCountdown {
    if ($script:CountdownTimer.Enabled) {
        $script:CountdownTimer.Stop()
        $script:StatusLabel.Text = $script:CountdownBase
    }
}

# ---------------------------------------------------------------------------
# Window
# ---------------------------------------------------------------------------

$script:Back = [Drawing.Color]::FromArgb(231, 234, 239)
$script:Text = [Drawing.Color]::FromArgb(31, 35, 40)
$script:Muted = [Drawing.Color]::FromArgb(107, 114, 128)
$script:Accent = [Drawing.Color]::FromArgb(43, 108, 223)
$script:AccentDark = [Drawing.Color]::FromArgb(27, 79, 173)
$script:Green = [Drawing.Color]::FromArgb(15, 110, 75)
$script:Amber = [Drawing.Color]::FromArgb(180, 83, 9)
$script:Red = [Drawing.Color]::FromArgb(180, 0, 0)
$script:Font = New-Object Drawing.Font('Segoe UI', 9.5)
$script:FontBold = New-Object Drawing.Font('Segoe UI', 9.5, [Drawing.FontStyle]::Bold)
$script:FontSmall = New-Object Drawing.Font('Segoe UI', 8.5)

# Draws the app icon (rounded blue square with sound bars) so no icon file is needed.
function New-AppIcon {
    $bmp = New-Object Drawing.Bitmap(64, 64)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $r = 14
    $path.AddArc(0, 0, $r * 2, $r * 2, 180, 90); $path.AddArc(64 - $r * 2, 0, $r * 2, $r * 2, 270, 90)
    $path.AddArc(64 - $r * 2, 64 - $r * 2, $r * 2, $r * 2, 0, 90); $path.AddArc(0, 64 - $r * 2, $r * 2, $r * 2, 90, 90)
    $path.CloseFigure()
    $g.FillPath((New-Object Drawing.SolidBrush($script:Accent)), $path)
    $white = New-Object Drawing.SolidBrush([Drawing.Color]::White)
    $heights = 14, 30, 42, 24, 12
    for ($i = 0; $i -lt 5; $i++) { $g.FillRectangle($white, 11 + $i * 9, 32 - $heights[$i] / 2, 5, $heights[$i]) }
    $g.Dispose()
    return [Drawing.Icon]::FromHandle($bmp.GetHicon())
}

# Creates a flat button in the shared style; primary buttons are blue.
# Gives a Play button its look: green with a play symbol, or red with a stop symbol while playing.
function Set-PlayLook {
    param($Button, [bool]$Playing)
    $c = $(if ($Playing) { [Drawing.Color]::FromArgb(200, 55, 55) } else { [Drawing.Color]::FromArgb(40, 150, 85) })
    $Button.Text = $(if ($Playing) { $script:IconStop } else { $script:IconPlay })
    $Button.BackColor = $c; $Button.ForeColor = [Drawing.Color]::White
    $Button.FlatAppearance.BorderColor = $c
    $Button.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb([int]($c.R * 0.85), [int]($c.G * 0.85), [int]($c.B * 0.85))
}

function New-FlatButton {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 100, [switch]$Primary, [int]$H = 30)
    $b = New-Object Windows.Forms.Button
    $b.Text = $Text; $b.SetBounds($X, $Y, $W, $H); $b.FlatStyle = 'Flat'; $b.Font = $script:Font
    $b.FlatAppearance.BorderSize = 1
    if ($Primary) {
        $b.BackColor = $script:Accent; $b.ForeColor = [Drawing.Color]::White
        $b.FlatAppearance.BorderColor = $script:Accent; $b.FlatAppearance.MouseOverBackColor = $script:AccentDark
    } else {
        $b.BackColor = [Drawing.Color]::White; $b.ForeColor = $script:Text
        $b.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(200, 205, 212)
    }
    $b.Cursor = 'Hand'
    return $b
}

# Creates a label with the shared font; small grey ones are used for hints under a setting.
function New-Label {
    param([string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H = 22, [switch]$Bold, [switch]$Hint)
    $l = New-Object Windows.Forms.Label
    $l.Text = $Text; $l.SetBounds($X, $Y, $W, $H); $l.BackColor = [Drawing.Color]::Transparent
    if ($Hint) { $l.Font = $script:FontSmall; $l.ForeColor = $script:Muted }
    elseif ($Bold) { $l.Font = $script:FontBold; $l.ForeColor = $script:Text }
    else { $l.Font = $script:Font; $l.ForeColor = $script:Text }
    return $l
}

# Stops a disabled item (one that needs ffmpeg) from being chosen: puts the previous choice back and returns $true.
function Test-ComboRevert {
    param($Combo)
    if (-not $Combo.Tag) { return $false }
    $i = $Combo.SelectedIndex
    if ($script:Updating -or $i -lt 0) { if ($i -ge 0) { $Combo.Tag.Prev = $i }; return $false }
    $flags = $Combo.Tag.Disabled
    if ($flags.Count -gt $i -and $flags[$i]) {
        $script:Updating = $true
        $Combo.SelectedIndex = $Combo.Tag.Prev
        $script:Updating = $false
        return $true
    }
    $Combo.Tag.Prev = $i
    return $false
}

# Paints a drop-down item, in grey with a note when it is disabled.
function Write-ComboItem {
    param($Combo, $E)
    if ($E.Index -lt 0) { return }
    $flags = $Combo.Tag.Disabled
    $dis = ($flags.Count -gt $E.Index) -and $flags[$E.Index]
    $inEdit = ($E.State -band [Windows.Forms.DrawItemState]::ComboBoxEdit) -ne 0
    $sel = (($E.State -band [Windows.Forms.DrawItemState]::Selected) -ne 0) -and -not $dis -and -not $inEdit
    $back = $(if ($sel) { [Drawing.SystemColors]::Highlight } else { [Drawing.SystemColors]::Window })
    $fore = $(if ($dis) { [Drawing.Color]::FromArgb(150, 155, 162) } elseif ($sel) { [Drawing.SystemColors]::HighlightText } else { [Drawing.SystemColors]::ControlText })
    $E.Graphics.FillRectangle((New-Object Drawing.SolidBrush($back)), $E.Bounds)
    $text = [string]$Combo.Items[$E.Index] + $(if ($dis) { '  (needs ffmpeg)' } else { '' })
    [Windows.Forms.TextRenderer]::DrawText($E.Graphics, $text, $Combo.Font, (New-Object Drawing.Point(($E.Bounds.X + 1), ($E.Bounds.Y + 1))), $fore)
}

# Creates a drop-down list at the given place.
function New-DropDown {
    param([int]$X, [int]$Y, [int]$W)
    $c = New-Object Windows.Forms.ComboBox
    $c.SetBounds($X, $Y, $W, 26); $c.DropDownStyle = 'DropDownList'; $c.Font = $script:Font
    $c.Tag = @{ Disabled = @(); Prev = 0 }
    $c.DrawMode = 'OwnerDrawFixed'
    $c.Add_DrawItem({ param($s, $e) Write-ComboItem $s $e })
    return $c
}

# Enables or disables the main controls depending on whether a conversion is running, the list is empty, or ffmpeg is needed.
function Update-MainState {
    Update-ReadyStatuses
    $has = $script:FileList.Items.Count -gt 0
    $canRun = (-not (Test-NeedsFfmpeg)) -or [bool]$script:Ffmpeg
    $inc = (Get-Included).Count
    $script:ConvertButton.Enabled = ($inc -gt 0) -and $canRun -and -not $script:Busy
    $script:AddButton.Enabled = -not $script:Busy
    $script:ClearButton.Enabled = $has -and -not $script:Busy
    $script:MainPlay.Enabled = $has -and -not $script:Busy
    $script:SettingsButton.Enabled = -not $script:Busy
    foreach ($c in $script:UseCaseCombo, $script:TargetCombo, $script:EncCombo, $script:ChCombo, $script:RateCombo) { $c.Enabled = -not $script:Busy }
    $script:DropHint.Visible = -not $has
    if (-not $script:Busy) {
        $cur = $script:StatusLabel.Text
        if (-not $cur -or $cur -like 'Tick the files*' -or $cur -like 'Note:*') {
            $note = $(if ($inc -gt 0) { Get-MainQualityNote } else { '' })
            if ($has -and $inc -eq 0) { $script:StatusLabel.ForeColor = $script:Muted; $script:StatusLabel.Text = 'Tick the files to convert.' }
            elseif ($note) { $script:StatusLabel.ForeColor = $script:Amber; $script:StatusLabel.Text = 'Note: ' + $note }
            else { $script:StatusLabel.Text = '' }
        }
    }
    $joining = Test-JoinMode
    $script:EditButton.Enabled = $has -and -not $script:Busy
    $grip = ([string][char]0x2261) + '  '
    foreach ($i in $script:FileList.Items) { $i.Text = $grip + $(if (Test-IsSilence ([string]$i.Tag)) { '(Gap)' } else { [IO.Path]::GetFileName([string]$i.Tag) }) }
    $script:OutputCombo.Enabled = ($inc -ge 2) -and -not $script:Busy
    $script:ConvertButton.Text = $(if ($joining) { 'Join and convert' } elseif ($inc -gt 1) { 'Convert all' } else { 'Convert' })
}

# Switches between the main screen and the Settings screen inside the same window.
function Show-Screen {
    param([ValidateSet('Main', 'Settings', 'Edit')][string]$Name)
    if ($Name -ne 'Edit') { Stop-Preview }
    $script:MainPanel.Visible = ($Name -eq 'Main')
    $script:SettingsPanel.Visible = ($Name -eq 'Settings')
    $script:EditPanel.Visible = ($Name -eq 'Edit')
    $script:EditNote.Visible = ($Name -eq 'Edit')
    if ($Name -eq 'Edit') { $script:EditNote.BringToFront() }
    Update-FfmpegStatus
    if ($Name -eq 'Settings') {
        $script:SetRemember.Checked = [bool]$script:Config.RememberLast
        $script:SetDefaultUse.SelectedIndex = [array]::IndexOf(@((Get-UseCases).Id), $script:Config.DefaultUseCase)
        $script:SetExists.SelectedIndex = [array]::IndexOf(@('Ask', 'Replace', 'KeepBoth'), $script:Config.IfExists)
        $script:SetCloseOn.Checked = [bool]$script:Config.CloseEnabled
        $script:SetClose.Value = [int]$script:Config.CloseSeconds
        $script:SetShortcut.Checked = [bool]$script:Config.RestoreShortcut
        $script:SetClose.Enabled = $script:SetCloseOn.Checked
        $script:SetDefaultUse.Enabled = -not $script:SetRemember.Checked
        $script:SetOutFolder.Text = [string]$script:Config.OutputFolder
    } else {
        Update-OptionHint
        Update-MainState
    }
}

# ---------------------------------------------------------------------------
# Build the window
# ---------------------------------------------------------------------------

$script:Config = Import-Config
try {
    if (-not ('MediaConvert.Converter' -as [type])) { Add-Type -TypeDefinition (Get-ConverterSource) -Language CSharp }
} catch {
    Write-Log ('Converter could not be compiled: ' + $_.Exception.Message)
    [void][System.Windows.Forms.MessageBox]::Show('The Windows audio converter could not be prepared. Nothing was changed. Details are in the log under %LOCALAPPDATA%\MediaConvert.', $script:AppName, 'OK', 'Error')
    return
}

$sha = ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([IO.File]::ReadAllBytes($PSCommandPath))) -replace '-', '').Substring(0, 8)

# Draws the app icon at any size as PNG bytes, for the icon file used by shortcuts.
function New-AppIconPng {
    param([int]$Size)
    $bmp = New-Object Drawing.Bitmap($Size, $Size)
    $g = [Drawing.Graphics]::FromImage($bmp); $g.SmoothingMode = 'AntiAlias'
    $k = $Size / 64.0
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $r = 14 * $k
    $path.AddArc(0, 0, 2 * $r, 2 * $r, 180, 90); $path.AddArc($Size - 2 * $r, 0, 2 * $r, 2 * $r, 270, 90)
    $path.AddArc($Size - 2 * $r, $Size - 2 * $r, 2 * $r, 2 * $r, 0, 90); $path.AddArc(0, $Size - 2 * $r, 2 * $r, 2 * $r, 90, 90)
    $path.CloseFigure()
    $g.FillPath((New-Object Drawing.SolidBrush($script:Accent)), $path)
    $white = New-Object Drawing.SolidBrush([Drawing.Color]::White)
    $heights = 14, 30, 42, 24, 12
    for ($i = 0; $i -lt 5; $i++) { $g.FillRectangle($white, (11 + $i * 9) * $k, (32 - $heights[$i] / 2.0) * $k, 5 * $k, $heights[$i] * $k) }
    $g.Dispose()
    $ms = New-Object IO.MemoryStream; $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    return , $ms.ToArray()
}

# Writes a multi-size .ico file so shortcuts and the taskbar show the app icon.
function Write-IconFile {
    param([string]$Path)
    $sizes = 16, 32, 48, 256
    $pngs = @(); foreach ($s in $sizes) { $pngs += , (New-AppIconPng $s) }
    $out = New-Object IO.MemoryStream; $w = New-Object IO.BinaryWriter($out)
    $w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
    $offset = 6 + 16 * $sizes.Count
    for ($i = 0; $i -lt $sizes.Count; $i++) {
        $b = $(if ($sizes[$i] -ge 256) { 0 } else { $sizes[$i] })
        $w.Write([byte]$b); $w.Write([byte]$b); $w.Write([byte]0); $w.Write([byte]0); $w.Write([uint16]1); $w.Write([uint16]32)
        $w.Write([uint32]$pngs[$i].Length); $w.Write([uint32]$offset); $offset += $pngs[$i].Length
    }
    foreach ($p in $pngs) { $w.Write($p) }
    $w.Flush(); [IO.File]::WriteAllBytes($Path, $out.ToArray())
}

# Reads the installed version from the registry stamp (null when not installed).
function Get-InstalledVersion {
    try { return [version](Get-ItemProperty -Path 'HKCU:\Software\MediaConvert' -ErrorAction Stop).Version } catch { return $null }
}

# Creates or repairs a shortcut that opens the given script with no console window and the app icon.
function Set-ShortcutIfNeeded {
    param([string]$Path, [string]$Script, [string]$Icon)
    $target = Join-Path $env:WINDIR 'System32\conhost.exe'
    $args = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "{0}"' -f $Script
    $shell = New-Object -ComObject WScript.Shell
    if (Test-Path -LiteralPath $Path) {
        $cur = $shell.CreateShortcut($Path)
        if ($cur.TargetPath -eq $target -and $cur.Arguments -eq $args -and $cur.IconLocation -eq ($Icon + ',0')) { return }
    }
    $l = $shell.CreateShortcut($Path)
    $l.TargetPath = $target; $l.Arguments = $args; $l.WorkingDirectory = Split-Path -Parent $Script
    $l.IconLocation = $Icon + ',0'; $l.Description = $script:AppName; $l.WindowStyle = 7
    $l.Save()
}

# Installs or upgrades: copies this script to the install folder, writes the icon, adds the Desktop and Start menu shortcuts, and stamps the version last. An older copy never downgrades. Returns what happened, or nothing.
function Sync-Install {
    $dest = Join-Path $script:DataDir 'MediaConvert.ps1'
    $icon = Join-Path $script:DataDir 'Media Convert.ico'
    if ($script:Config.RestoreShortcut -and (Test-Path -LiteralPath $dest) -and (Test-Path -LiteralPath $icon)) {
        # when the setting is ticked, put the Desktop shortcut back if it was deleted
        $lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Media Convert.lnk'
        if (-not (Test-Path -LiteralPath $lnk)) { try { Set-ShortcutIfNeeded $lnk $dest $icon } catch { } }
    }
    if ($PSCommandPath -eq $dest) { return $null }
    $current = [version]$script:Version
    $installed = Get-InstalledVersion
    if ($installed -and $installed -gt $current) { return $null }
    $same = $false
    if ($installed -and $installed -eq $current -and (Test-Path -LiteralPath $dest) -and (Test-Path -LiteralPath $icon)) {
        $a = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([IO.File]::ReadAllBytes($PSCommandPath)))
        $b = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([IO.File]::ReadAllBytes($dest)))
        $same = ($a -eq $b)
    }
    if ($same) { return $null }
    try {
        [void](New-Item -ItemType Directory -Path $script:DataDir -Force)
        Copy-Item -LiteralPath $PSCommandPath -Destination $dest -Force
        Write-IconFile $icon
        Set-ShortcutIfNeeded (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Media Convert.lnk') $dest $icon
        Set-ShortcutIfNeeded (Join-Path ([Environment]::GetFolderPath('Programs')) 'Media Convert.lnk') $dest $icon
        [void](New-Item -Path 'HKCU:\Software\MediaConvert' -Force)
        Set-ItemProperty -Path 'HKCU:\Software\MediaConvert' -Name Version -Value $script:Version
    } catch { return $null }
    if (-not $installed) { return [pscustomobject]@{ Kind = 'installed'; From = $null } }
    if ($installed -lt $current) { return [pscustomobject]@{ Kind = 'upgraded'; From = $installed } }
    return $null
}
$script:InstallNote = Sync-Install

$form = New-Object Windows.Forms.Form
$form.Text = $script:AppName
$form.ClientSize = New-Object Drawing.Size(640, 540)
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.BackColor = $script:Back
$form.Font = $script:Font
$form.AllowDrop = $true
$form.KeyPreview = $true
$form.Icon = New-AppIcon
$form.StartPosition = 'CenterScreen'
# Restore the last position when it is still on a connected monitor (any monitor, including ones left of or above the main one).
if (-not ($script:Config.WindowX -eq -1 -and $script:Config.WindowY -eq -1)) {
    $saved = New-Object Drawing.Rectangle([int]$script:Config.WindowX, [int]$script:Config.WindowY, 200, 100)
    $onScreen = $false
    foreach ($scr in [Windows.Forms.Screen]::AllScreens) { if ($scr.WorkingArea.IntersectsWith($saved)) { $onScreen = $true } }
    if ($onScreen) {
        $form.StartPosition = 'Manual'
        $form.Location = New-Object Drawing.Point([int]$script:Config.WindowX, [int]$script:Config.WindowY)
    }
}

$bar = New-Object Windows.Forms.Panel
$bar.SetBounds(0, 0, 640, 4); $bar.BackColor = $script:Accent
$form.Controls.Add($bar)

$script:VersionLabel = New-Label ('v{0} - {1}' -f $script:Version, $sha) 16 512 260 20 -Hint
$script:VersionLabel.Cursor = 'Hand'
$script:VersionLabel.Add_Click({ Start-Process $script:RepoUrl })
$form.Controls.Add($script:VersionLabel)

$script:CountdownTimer = New-Object Windows.Forms.Timer
$script:CountdownTimer.Interval = 1000
$script:CountdownTimer.Add_Tick({
    $script:CountdownLeft--
    if ($script:CountdownLeft -le 0) { $script:CountdownTimer.Stop(); $form.Close(); return }
    $script:StatusLabel.Text = '{0}. Closing in {1} s, click anywhere to stay open.' -f $script:CountdownBase, $script:CountdownLeft
})

# After an ffmpeg install, makes sure its folder is on the user PATH (winget usually does this through its Links folder) so other programs find it too.
function Add-FfmpegToPath {
    $dirs = @(Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links')
    $pkgs = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Path -LiteralPath $pkgs) {
        $hit = Get-ChildItem -LiteralPath $pkgs -Filter ffmpeg.exe -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($hit) { $dirs += $hit.DirectoryName }
    }
    $dir = $dirs | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'ffmpeg.exe') } | Select-Object -First 1
    if (-not $dir) { return }
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @($user -split ';' | Where-Object { $_ })
    if (-not ($parts | Where-Object { $_.TrimEnd('\') -ieq $dir.TrimEnd('\') })) {
        [Environment]::SetEnvironmentVariable('Path', (($parts + $dir) -join ';'), 'User')
        Write-Log ('Added to PATH: ' + $dir)
    }
}

$script:InstallTimer = New-Object Windows.Forms.Timer
$script:InstallTimer.Interval = 1500
$script:InstallTimer.Add_Tick({
    if ($script:InstallProc -and -not $script:InstallProc.HasExited) { return }
    $script:InstallTimer.Stop()
    Add-FfmpegToPath
    Update-FfmpegStatus
    if ($script:Ffmpeg) { Write-Log ('ffmpeg installed: ' + $script:Ffmpeg.Version) }
    else {
        $script:FfmpegStatus.Text = 'Install did not finish. You can run: winget install Gyan.FFmpeg'
        $script:FfmpegStatus.ForeColor = $script:Red
        Write-Log 'ffmpeg install did not finish'
    }
})

# ----- Main screen -----
$script:MainPanel = New-Object Windows.Forms.Panel
$script:MainPanel.SetBounds(0, 4, 640, 500); $script:MainPanel.BackColor = $script:Back
$form.Controls.Add($script:MainPanel)
$mp = $script:MainPanel.Controls

[void]$mp.Add((New-Label 'Convert audio files' 16 12 608 24 -Bold))
[void]$mp.Add((New-Label 'Drop audio or video files here, or use Add files. Tick the ones to convert.' 16 36 608 20 -Hint))

$script:AddButton = New-FlatButton 'Add files' 16 62 90 -H 28
$script:EditButton = New-FlatButton 'Edit' 112 62 60 -H 28
$script:ClearButton = New-FlatButton 'Clear' 178 62 70 -H 28
foreach ($b in $script:AddButton, $script:EditButton, $script:ClearButton) { [void]$mp.Add($b) }
$script:OutputCombo = New-DropDown 376 62 248
[void]$script:OutputCombo.Items.Add('Each file separately'); [void]$script:OutputCombo.Items.Add('One joined file')
$script:OutputCombo.SelectedIndex = 0
[void]$mp.Add($script:OutputCombo)
$null = 0


$card = New-Object Windows.Forms.Panel
$card.SetBounds(16, 98, 608, 146); $card.BackColor = [Drawing.Color]::White; $card.AllowDrop = $true
[void]$mp.Add($card)

$script:FileList = New-Object Windows.Forms.ListView
$script:FileList.SetBounds(1, 1, 606, 144)
$script:FileList.View = 'Details'; $script:FileList.CheckBoxes = $true; $script:FileList.FullRowSelect = $true; $script:FileList.HeaderStyle = 'Nonclickable'; $script:FileList.ShowItemToolTips = $true
$script:FileList.BorderStyle = 'None'; $script:FileList.Font = $script:Font; $script:FileList.AllowDrop = $true
$script:FileList.BackColor = [Drawing.Color]::White
foreach ($col in @(@('File', 108), @('Format', 60), @('Rate', 62), @('Channels', 72), @('Quality', 68), @('Length', 50), @('Size', 56), @('Status', 96), @('', 24))) { [void]$script:FileList.Columns.Add($col[0], $col[1]) }
$card.Controls.Add($script:FileList)

$script:DropHint = New-Label 'Drop files here' 1 70 606 30
$script:DropHint.TextAlign = 'MiddleCenter'; $script:DropHint.ForeColor = $script:Muted; $script:DropHint.Font = New-Object Drawing.Font('Segoe UI', 12)
$script:DropHint.BackColor = [Drawing.Color]::White; $script:DropHint.Enabled = $false
$card.Controls.Add($script:DropHint)
$script:DropHint.BringToFront()

[void]$mp.Add((New-Label 'Use case' 16 254 300 22 -Bold))
[void]$mp.Add((New-Label 'Convert to' 406 254 200 22 -Bold))
$script:UseCaseCombo = New-DropDown 16 278 380
foreach ($u in (Get-UseCases)) { [void]$script:UseCaseCombo.Items.Add($u.Name) }
$script:TargetCombo = New-DropDown 406 278 218
foreach ($t in $script:Targets) { [void]$script:TargetCombo.Items.Add($t) }
[void]$mp.Add($script:UseCaseCombo); [void]$mp.Add($script:TargetCombo)

$script:EncLabel = New-Label 'Encoding' 16 312 190 22 -Bold
[void]$mp.Add($script:EncLabel)
[void]$mp.Add((New-Label 'Channels' 216 312 190 22 -Bold))
[void]$mp.Add((New-Label 'Sample rate' 416 312 200 22 -Bold))
$script:EncCombo = New-DropDown 16 336 190
$script:ChCombo = New-DropDown 216 336 190
$script:RateCombo = New-DropDown 416 336 208
[void]$mp.Add($script:EncCombo); [void]$mp.Add($script:ChCombo); [void]$mp.Add($script:RateCombo)
$script:OptionHint = New-Label '' 16 368 608 34 -Hint
[void]$mp.Add($script:OptionHint)

$script:Progress = New-Object Windows.Forms.ProgressBar
$script:Progress.SetBounds(16, 406, 608, 8); $script:Progress.Style = 'Continuous'
[void]$mp.Add($script:Progress)
$script:StatusLabel = New-Label '' 16 420 608 22
[void]$mp.Add($script:StatusLabel)

$script:ConvertButton = New-FlatButton 'Convert' 16 460 130 -Primary
$script:MainPlay = New-FlatButton 'Play' 154 460 90
Set-PlayLook $script:MainPlay $false
$script:SettingsButton = New-FlatButton 'Settings' 416 460 100
$closeMain = New-FlatButton 'Exit' 524 460 100
foreach ($b in $script:ConvertButton, $script:MainPlay, $script:SettingsButton, $closeMain) { [void]$mp.Add($b) }



# ----- Edit screen -----
$script:EditPanel = New-Object Windows.Forms.Panel
$script:EditPanel.SetBounds(0, 4, 640, 500); $script:EditPanel.BackColor = $script:Back; $script:EditPanel.Visible = $false
$form.Controls.Add($script:EditPanel)
$ep = $script:EditPanel.Controls

$script:EditTitle = New-Label '' 16 12 240 24 -Bold
$script:EditTitle.AutoEllipsis = $true
[void]$ep.Add($script:EditTitle)
$script:EditHint = New-Label '' 16 35 608 16 -Hint
[void]$ep.Add($script:EditHint)
$script:EditQuality = New-Label '' 16 49 608 15 -Hint
$script:EditQuality.ForeColor = $script:Amber
[void]$ep.Add($script:EditQuality)

$script:WaveCard = New-Object Windows.Forms.Panel
$script:WaveCard.SetBounds(46, 64, 578, 150); $script:WaveCard.BackColor = [Drawing.Color]::White
[void]$ep.Add($script:WaveCard)
$script:WavePanel = New-Object Windows.Forms.Panel
$script:WavePanel.SetBounds(0, 0, 578, 150)
[Windows.Forms.Control].GetProperty('DoubleBuffered', [Reflection.BindingFlags]'Instance,NonPublic').SetValue($script:WavePanel, $true)
$script:WaveCard.Controls.Add($script:WavePanel)

$script:ChkLeft = New-Object Windows.Forms.CheckBox
$script:ChkLeft.SetBounds(14, 105, 32, 22); $script:ChkLeft.Text = 'L'; $script:ChkLeft.Font = $script:FontBold; $script:ChkLeft.Checked = $true
$script:ChkRight = New-Object Windows.Forms.CheckBox
$script:ChkRight.SetBounds(14, 170, 32, 22); $script:ChkRight.Text = 'R'; $script:ChkRight.Font = $script:FontBold; $script:ChkRight.Checked = $true
[void]$ep.Add($script:ChkLeft); [void]$ep.Add($script:ChkRight)

$script:RangeBar = New-Object Windows.Forms.Panel
$script:RangeBar.SetBounds(46, 218, 578, 34); $script:RangeBar.BackColor = [Drawing.Color]::White; $script:RangeBar.Cursor = [Windows.Forms.Cursors]::SizeWE
[Windows.Forms.Control].GetProperty('DoubleBuffered', [Reflection.BindingFlags]'Instance,NonPublic').SetValue($script:RangeBar, $true)
[void]$ep.Add($script:RangeBar)

# Start and stop are two matching steppers (- time +) with the nudge size between them.
[void]$ep.Add((New-Label 'Start' 16 256 100 20 -Bold))
$script:StartMinus = New-FlatButton '-' 16 278 38 -H 32
$script:StartTime = New-Label '0:00.000' 54 278 112 32 -Bold
$script:StartPlus = New-FlatButton '+' 166 278 38 -H 32
[void]$ep.Add((New-Label 'Stop' 436 256 100 20 -Bold))
$script:EndMinus = New-FlatButton '-' 436 278 38 -H 32
$script:EndTime = New-Label '0:00.000' 474 278 112 32 -Bold
$script:EndPlus = New-FlatButton '+' 586 278 38 -H 32
foreach ($tl in @(@($script:StartTime, $script:Green), @($script:EndTime, $script:Red))) {
    $tl[0].BackColor = [Drawing.Color]::White; $tl[0].TextAlign = 'MiddleCenter'; $tl[0].BorderStyle = 'FixedSingle'; $tl[0].ForeColor = $tl[1]
}
foreach ($c in $script:StartMinus, $script:StartTime, $script:StartPlus, $script:EndMinus, $script:EndTime, $script:EndPlus) { [void]$ep.Add($c) }

$nl = New-Label 'Nudge by' 264 256 112 20 -Hint
$nl.TextAlign = 'MiddleCenter'
[void]$ep.Add($nl)
$script:NudgeSteps = @(0.5, 1, 2.5, 5, 10, 20, 25, 50, 100, 250, 500, 1000)
$script:NudgeBox = New-DropDown 264 280 112
foreach ($n in $script:NudgeSteps) { [void]$script:NudgeBox.Items.Add(('{0} ms' -f $n)) }
$script:NudgeBox.SelectedIndex = 4
[void]$ep.Add($script:NudgeBox)
$script:EditLength = New-Label '' 16 318 608 20 -Hint
[void]$ep.Add($script:EditLength)

# Volume is a stepped slider with the original level in the middle.
[void]$ep.Add((New-Label 'Volume' 16 350 56 22))
$script:VolumeBox = New-Object Windows.Forms.TrackBar
$script:VolumeBox.SetBounds(76, 340, 220, 42); $script:VolumeBox.Minimum = 0; $script:VolumeBox.Maximum = 36; $script:VolumeBox.TickFrequency = 3
$script:VolumeBox.LargeChange = 3; $script:VolumeBox.SmallChange = 1; $script:VolumeBox.Value = 18; $script:VolumeBox.TickStyle = 'BottomRight'; $script:VolumeBox.AutoSize = $false; $script:VolumeBox.BackColor = $script:Back
[void]$ep.Add($script:VolumeBox)
$script:VolumeLabel = New-Label 'Original' 300 350 84 22 -Bold
[void]$ep.Add($script:VolumeLabel)
$script:ResetTrim = New-FlatButton 'Reset' 524 386 100
$script:StripTip = New-Object Windows.Forms.ToolTip
[void]$ep.Add($script:ResetTrim)

$script:PlayButton = New-FlatButton $script:IconPlay 154 460 90
Set-PlayLook $script:PlayButton $false
[void]$ep.Add($script:PlayButton)
$script:LoopOut = New-Object Windows.Forms.CheckBox
$script:LoopOut.SetBounds(16, 389, 120, 22); $script:LoopOut.Text = 'Loop output'; $script:LoopOut.Font = $script:Font
[void]$ep.Add($script:LoopOut)
$script:RepeatBox = New-Object Windows.Forms.NumericUpDown
$script:RepeatBox.SetBounds(140, 387, 56, 26); $script:RepeatBox.Minimum = 2; $script:RepeatBox.Maximum = 99; $script:RepeatBox.Value = 2; $script:RepeatBox.Enabled = $false
[void]$ep.Add($script:RepeatBox)
$script:LoopLabel = New-Label 'times in total' 202 391 110 22 -Hint
[void]$ep.Add($script:LoopLabel)
$doneEdit = New-FlatButton 'Close' 524 460 100 -Primary
[void]$ep.Add($doneEdit)
$editHelp = New-FlatButton 'Help' 416 460 100
$editHelp.Add_Click({ Start-Process ($script:RepoUrl + '#readme') })
[void]$ep.Add($editHelp)
$script:SaveClip = New-FlatButton 'Save clip' 16 460 130 -Primary
$script:StripTip = New-Object Windows.Forms.ToolTip
$script:StripTip.SetToolTip($script:SaveClip, 'Saves this file with its trim, channels, volume and loop as a new numbered file, using the output options from the main screen.')
[void]$ep.Add($script:SaveClip)
$script:EditSaved = New-Label '' 16 426 500 20 -Bold
$script:EditSaved.Cursor = [Windows.Forms.Cursors]::Hand
[void]$ep.Add($script:EditSaved)
$script:EditNote = New-Label 'Close keeps your edits and returns to the main screen. They are used when you convert.' 300 507 324 32 -Hint
$script:EditNote.TextAlign = 'TopRight'; $script:EditNote.Visible = $false
$form.Controls.Add($script:EditNote); $script:EditNote.BringToFront()
$script:PauseLabel = New-Label 'Gap' 488 13 50 22 -Bold
[void]$ep.Add($script:PauseLabel)
$script:RemoveSilence = New-FlatButton '-' 540 8 40 -H 28
$script:AddSilence = New-FlatButton '+' 584 8 40 -H 28
$script:MatchVol = New-FlatButton ([char]::ConvertFromUtf32(0x1F50A) + ' Match to selected clip') 390 342 234 -H 30
$script:MatchVol.Font = New-Object Drawing.Font('Segoe UI Symbol', 9.5)
[void]$ep.Add($script:MatchVol)
[void]$ep.Add($script:RemoveSilence)
[void]$ep.Add($script:AddSilence)

$script:Strip = New-Object Windows.Forms.Panel
$script:Strip.SetBounds(46, 66, 578, 148); $script:Strip.BackColor = [Drawing.Color]::White; $script:Strip.Visible = $false; $script:Strip.Cursor = [Windows.Forms.Cursors]::Hand
[Windows.Forms.Control].GetProperty('DoubleBuffered', [Reflection.BindingFlags]'Instance,NonPublic').SetValue($script:Strip, $true)
[void]$ep.Add($script:Strip)
$script:StripTip = New-Object Windows.Forms.ToolTip
$script:StripTip.SetToolTip($script:Strip, 'Drag a block to move it. Drag a block edge to trim it (or stretch a gap).')
$script:StripTip.SetToolTip($script:MatchVol, 'Sets every other clip to the same peak level as the selected clip.')
$script:StripTip.SetToolTip($script:ChkLeft, 'Left channel'); $script:StripTip.SetToolTip($script:ChkRight, 'Right channel')

# the selected gap's length, in the top bar: type it, use the arrows, or drag the amber edge of the gap on the timeline
$script:GapLenLabel = New-Label 'Gap length (s)' 280 13 112 22 -Bold
$script:GapLenLabel.Visible = $false
[void]$ep.Add($script:GapLenLabel)
$script:SilenceBox = New-Object Windows.Forms.NumericUpDown
$script:SilenceBox.SetBounds(396, 9, 84, 26); $script:SilenceBox.DecimalPlaces = 3; $script:SilenceBox.Minimum = 0.01; $script:SilenceBox.Maximum = 120; $script:SilenceBox.Increment = 0.01; $script:SilenceBox.Value = 1
$script:SilenceBox.Visible = $false
[void]$ep.Add($script:SilenceBox)
$script:ClipPanel = New-Object Windows.Forms.Panel
$script:ClipPanel.SetBounds(0, 218, 640, 164); $script:ClipPanel.BackColor = $script:Back
$clipControls = @($ep | Where-Object { $_.Top -ge 218 -and $_.Top -lt 384 -and $_ -ne $script:PlayButton })
foreach ($c in $clipControls) { $c.Top = $c.Top - 218; $script:ClipPanel.Controls.Add($c) }
[void]$ep.Add($script:ClipPanel)
$script:PlayButton.BringToFront()

$script:PlayTimer = New-Object Windows.Forms.Timer
$script:PlayTimer.Interval = 40
$script:PlayTimer.Add_Tick({
    if (-not $script:PlayWatch) { Stop-Preview; return }
    if ($script:PlayWatch.Elapsed.TotalSeconds -ge ($script:PlayLength - $script:PlayBase) + 0.15) { Stop-Preview; return }
    $script:WavePanel.Invalidate()
    if ($script:Strip.Visible) { $script:Strip.Invalidate() }
})
$script:WavePanel.Add_Paint({ param($s, $e) Write-Waveform $e.Graphics $s.Width $s.Height })

# ----- Settings screen -----
$script:SettingsPanel = New-Object Windows.Forms.Panel
$script:SettingsPanel.SetBounds(0, 4, 640, 500); $script:SettingsPanel.BackColor = $script:Back; $script:SettingsPanel.Visible = $false
$form.Controls.Add($script:SettingsPanel)
$sp = $script:SettingsPanel.Controls

[void]$sp.Add((New-Label 'Settings' 16 12 608 24 -Bold))

$sc = New-Object Windows.Forms.Panel
$sc.SetBounds(16, 44, 608, 400); $sc.BackColor = [Drawing.Color]::White
[void]$sp.Add($sc)
$cc = $sc.Controls

$script:SetRemember = New-Object Windows.Forms.CheckBox
$script:SetRemember.SetBounds(16, 12, 560, 24); $script:SetRemember.Text = 'Remember last used settings'; $script:SetRemember.Font = $script:FontBold
[void]$cc.Add($script:SetRemember)
[void]$cc.Add((New-Label 'Reopens with the use case, output type and options from last time.' 16 38 572 18 -Hint))

[void]$cc.Add((New-Label 'Default use case (used when remembering is off)' 16 62 560 22 -Bold))
$script:SetDefaultUse = New-DropDown 16 86 572
foreach ($u in (Get-UseCases)) { if ($u.Id -ne 'custom') { [void]$script:SetDefaultUse.Items.Add($u.Name) } }
[void]$cc.Add($script:SetDefaultUse)

[void]$cc.Add((New-Label 'If the converted file already exists' 16 120 560 22 -Bold))
$script:SetExists = New-DropDown 16 144 572
[void]$script:SetExists.Items.Add('Ask me each time'); [void]$script:SetExists.Items.Add('Replace it'); [void]$script:SetExists.Items.Add('Keep both (add a number)')
[void]$cc.Add($script:SetExists)

[void]$cc.Add((New-Label 'Save converted files to' 16 178 560 22 -Bold))
$script:SetOutFolder = New-Object Windows.Forms.TextBox
$script:SetOutFolder.SetBounds(16, 202, 330, 26); $script:SetOutFolder.ReadOnly = $true; $script:SetOutFolder.Font = $script:Font
[void]$cc.Add($script:SetOutFolder)
$browseOut = New-FlatButton 'Browse' 354 200 110 -H 28
$clearOut = New-FlatButton 'Clear' 472 200 116 -H 28
[void]$cc.Add($browseOut); [void]$cc.Add($clearOut)
[void]$cc.Add((New-Label 'Empty means the same folder as each original. Originals are never changed.' 16 230 572 18 -Hint))

$script:SetCloseOn = New-Object Windows.Forms.CheckBox
$script:SetCloseOn.SetBounds(16, 258, 290, 24); $script:SetCloseOn.Text = 'Close the app after Complete'; $script:SetCloseOn.Font = $script:FontBold
[void]$cc.Add($script:SetCloseOn)
$script:SetClose = New-Object Windows.Forms.NumericUpDown
$script:SetClose.SetBounds(316, 258, 60, 26); $script:SetClose.Minimum = 1; $script:SetClose.Maximum = 60; $script:SetClose.Value = 5
[void]$cc.Add($script:SetClose)
[void]$cc.Add((New-Label 'seconds' 382 261 80 20))

$script:SetShortcut = New-Object Windows.Forms.CheckBox
$script:SetShortcut.SetBounds(16, 288, 560, 24); $script:SetShortcut.Text = 'Put the Desktop shortcut back if it is missing'; $script:SetShortcut.Font = $script:FontBold
[void]$cc.Add($script:SetShortcut)

[void]$cc.Add((New-Label 'ffmpeg' 16 320 100 22 -Bold))
$script:FfmpegStatus = New-Label '' 16 344 430 22
[void]$cc.Add($script:FfmpegStatus)
$script:InstallButton = New-FlatButton 'Install ffmpeg' 458 340 130 -H 28
[void]$cc.Add($script:InstallButton)

$openCfg = New-FlatButton 'Open settings file' 16 366 140 -H 30
$openLog = New-FlatButton 'Open log' 164 366 100 -H 30
$resetButton = New-FlatButton 'Reset' 272 366 90 -H 30
foreach ($b in $openCfg, $openLog, $resetButton) { [void]$cc.Add($b) }

$saveButton = New-FlatButton 'Save' 16 460 100 -Primary
$helpButton = New-FlatButton 'Help' 416 460 100
$closeSettings = New-FlatButton 'Close' 524 460 100
foreach ($b in $saveButton, $helpButton, $closeSettings) { [void]$sp.Add($b) }

$resetMenu = New-Object Windows.Forms.ContextMenuStrip
$miDefaults = $resetMenu.Items.Add('Restore default settings')
$miAll = $resetMenu.Items.Add('Remove all app data (settings and log)')

# ----- Events -----
$dragEnter = {
    param($s, $e)
    if ($e.Data.GetDataPresent([Windows.Forms.ListViewItem])) { $e.Effect = 'Move' }
    elseif ($e.Data.GetDataPresent([Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = 'Copy' } else { $e.Effect = 'None' }
}
# Works out where a dragged row would be inserted: the row index and the side of the row under the pointer.
function Get-RowDropTarget {
    param($X, $Y)
    $pt = $script:FileList.PointToClient((New-Object Drawing.Point($X, $Y)))
    $hit = $script:FileList.GetItemAt(5, $pt.Y)
    if (-not $hit) { return [pscustomobject]@{ Index = $script:FileList.Items.Count - 1; After = $true } }
    $b = $hit.GetBounds([Windows.Forms.ItemBoundsPortion]::Entire)
    return [pscustomobject]@{ Index = $hit.Index; After = ($pt.Y -gt ($b.Top + $b.Height / 2)) }
}
$script:FileList.Add_ItemDrag({
    param($s, $e)
    if (-not $script:Busy) { [void]$script:FileList.DoDragDrop($e.Item, [Windows.Forms.DragDropEffects]::Move) }
})
$script:FileList.Add_DragOver({
    param($s, $e)
    if ($e.Data.GetDataPresent([Windows.Forms.ListViewItem])) {
        $e.Effect = 'Move'
        $t = Get-RowDropTarget $e.X $e.Y
        $script:FileList.InsertionMark.Index = $t.Index
        $script:FileList.InsertionMark.AppearsAfterItem = $t.After
    } elseif ($e.Data.GetDataPresent([Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = 'Copy' } else { $e.Effect = 'None' }
})
$script:FileList.Add_DragLeave({ $script:FileList.InsertionMark.Index = -1 })
$dragDrop = {
    param($s, $e)
    Stop-CloseCountdown
    if ($e.Data.GetDataPresent([Windows.Forms.ListViewItem])) {
        $item = $e.Data.GetData([Windows.Forms.ListViewItem])
        $t = Get-RowDropTarget $e.X $e.Y
        $script:FileList.InsertionMark.Index = -1
        $to = $t.Index + $(if ($t.After) { 1 } else { 0 })
        $from = $item.Index
        if ($from -lt $to) { $to-- }
        if ($to -ne $from) {
            $script:FileList.Items.RemoveAt($from)
            [void]$script:FileList.Items.Insert($to, $item)
            $item.Selected = $true
        }
        return
    }
    if (-not $script:Busy -and $script:MainPanel.Visible) { Add-InputFiles ([string[]]$e.Data.GetData([Windows.Forms.DataFormats]::FileDrop)) }
}
foreach ($c in $form, $card, $script:FileList) { $c.Add_DragEnter($dragEnter); $c.Add_DragDrop($dragDrop) }

$form.Add_MouseDown({ Stop-CloseCountdown })
$script:StatusLabel.Add_Click({ Stop-CloseCountdown })
$script:FileList.Add_Click({ Stop-CloseCountdown })
$script:FileList.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq 'Delete' -and -not $script:Busy) {
        foreach ($i in @($script:FileList.SelectedItems)) { $script:FileList.Items.Remove($i) }
        Update-MainState
    }
})

$script:UseCaseCombo.Add_SelectedIndexChanged({
    if (Test-ComboRevert $script:UseCaseCombo) { return }
    if ($script:Updating -or $script:UseCaseCombo.SelectedIndex -lt 0) { return }
    $id = (Get-UseCases)[$script:UseCaseCombo.SelectedIndex].Id
    if ($id -eq 'custom') { $script:UseCaseId = 'custom'; Update-DefaultMarks } else { Set-UseCase $id }
    Reset-DoneRows; Save-LastUsed; Update-MainState
})
$script:TargetCombo.Add_SelectedIndexChanged({
    if (Test-ComboRevert $script:TargetCombo) { return }
    if ($script:Updating -or $script:TargetCombo.SelectedIndex -lt 0) { return }
    $old = Get-CurrentOptions
    $script:Target = [string]$script:TargetCombo.SelectedItem
    $uc = Get-UseCase $script:UseCaseId
    $enc = if ($script:Target -eq $uc.Target) { $uc.Enc } else { 'pcm16' }
    $kbps = if ($old.Kbps -gt 0) { $old.Kbps } elseif ($uc.Kbps -gt 0) { $uc.Kbps } else { 128 }
    Set-OptionLists -Enc $enc -Ch $old.Ch -Rate $old.Rate -Kbps $kbps
    Sync-UseCase
    Reset-DoneRows; Save-LastUsed; Update-MainState
})
$optionChanged = {
    if (Test-ComboRevert $this) { return }
    if ($script:Updating -or $this.SelectedIndex -lt 0) { return }
    Sync-UseCase
    Update-OptionHint
    Reset-DoneRows; Save-LastUsed; Update-MainState
}
foreach ($c in $script:EncCombo, $script:ChCombo, $script:RateCombo) { $c.Add_SelectedIndexChanged($optionChanged) }

$script:AddButton.Add_Click({
    Stop-CloseCountdown
    $dlg = New-Object Windows.Forms.OpenFileDialog
    $dlg.Multiselect = $true
    $dlg.Title = 'Choose audio or video files'
    $dlg.Filter = 'Audio and video (*.mp3;*.mp4;*.wav;*.m4r;*.wma;*.m4a;*.aac;*.mov;*.mkv;*.avi;*.webm;*.flac;*.ogg;*.opus)|*.mp3;*.mp4;*.wav;*.m4r;*.wma;*.m4a;*.aac;*.mov;*.mkv;*.avi;*.webm;*.flac;*.ogg;*.opus|All files (*.*)|*.*'
    if ($dlg.ShowDialog() -eq 'OK') { Add-InputFiles $dlg.FileNames }
})
$script:ClearButton.Add_Click({ Stop-CloseCountdown; $script:FileList.Items.Clear(); $script:Edits = @{}; $script:StatusLabel.Text = ''; Update-MainState })
$script:ConvertButton.Add_Click({ Invoke-ConvertAll })
$script:SettingsButton.Add_Click({ Stop-CloseCountdown; Show-Screen 'Settings' })
$closeMain.Add_Click({ $form.Close() })
$closeSettings.Add_Click({ Show-Screen 'Main' })
$helpButton.Add_Click({ Start-Process ($script:RepoUrl + '#readme') })

$script:SetCloseOn.Add_CheckedChanged({ $script:SetClose.Enabled = $script:SetCloseOn.Checked })
$browseOut.Add_Click({
    $dlg = New-Object Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Choose where converted files are saved'
    if ($script:SetOutFolder.Text -and (Test-Path -LiteralPath $script:SetOutFolder.Text)) { $dlg.SelectedPath = $script:SetOutFolder.Text }
    if ($dlg.ShowDialog() -eq 'OK') { $script:SetOutFolder.Text = $dlg.SelectedPath }
})
$clearOut.Add_Click({ $script:SetOutFolder.Text = '' })
$script:SetRemember.Add_CheckedChanged({ $script:SetDefaultUse.Enabled = -not $script:SetRemember.Checked })
$script:InstallButton.Add_Click({
    $script:InstallButton.Enabled = $false
    $script:InstallButton.Text = 'Installing...'
    $script:FfmpegStatus.Text = 'Installing, a winget window is open. Please wait.'
    $script:FfmpegStatus.ForeColor = $script:Text
    Write-Log 'Installing ffmpeg with winget'
    $script:InstallProc = Start-Process -FilePath 'winget.exe' -ArgumentList 'install --id Gyan.FFmpeg -e --accept-source-agreements --accept-package-agreements' -PassThru
    $script:InstallTimer.Start()
})

$saveButton.Add_Click({
    $script:Config.RememberLast = [bool]$script:SetRemember.Checked
    $nonCustom = @((Get-UseCases) | Where-Object { $_.Id -ne 'custom' })
    $script:Config.DefaultUseCase = $nonCustom[[math]::Max(0, $script:SetDefaultUse.SelectedIndex)].Id
    $script:Config.IfExists = @('Ask', 'Replace', 'KeepBoth')[[math]::Max(0, $script:SetExists.SelectedIndex)]
    $script:Config.OutputFolder = $script:SetOutFolder.Text.Trim()
    $script:Config.CloseEnabled = [bool]$script:SetCloseOn.Checked
    $script:Config.CloseSeconds = [int]$script:SetClose.Value
    $script:Config.RestoreShortcut = [bool]$script:SetShortcut.Checked
    Save-Config
    Show-Screen 'Main'
})
$openCfg.Add_Click({
    if (-not (Test-Path -LiteralPath $script:ConfigPath)) { Save-Config }
    Start-Process notepad.exe -ArgumentList ('"{0}"' -f $script:ConfigPath)
})
$openLog.Add_Click({
    if (-not (Test-Path -LiteralPath $script:LogPath)) { Write-Log 'Log opened' }
    Start-Process notepad.exe -ArgumentList ('"{0}"' -f $script:LogPath)
})
$resetButton.Add_Click({ $resetMenu.Show($resetButton, 0, $resetButton.Height) })
$miDefaults.Add_Click({
    if ([Windows.Forms.MessageBox]::Show('Restore all settings to their defaults? The log is kept.', $script:AppName, 'YesNo', 'Question') -eq 'Yes') {
        $script:Config = Get-DefaultConfig; Save-Config; Initialize-Selection; Show-Screen 'Settings'
    }
})
$miAll.Add_Click({
    if ([Windows.Forms.MessageBox]::Show('Remove the settings file and the log? Your audio files are not touched.', $script:AppName, 'YesNo', 'Warning') -eq 'Yes') {
        Remove-Item -LiteralPath $script:ConfigPath, $script:LogPath -Force -ErrorAction SilentlyContinue
        $script:Config = Get-DefaultConfig; Initialize-Selection; Show-Screen 'Settings'
    }
})

$script:EditButton.Add_Click({
    Stop-CloseCountdown
    $item = $null
    if ($script:FileList.SelectedItems.Count -gt 0) { $item = $script:FileList.SelectedItems[0] } elseif ($script:FileList.Items.Count -gt 0) { $item = $script:FileList.Items[0] }
    if ($item) { $item.Checked = $true; Open-Editor ([string]$item.Tag) }
})
$script:FileList.Add_DoubleClick({
    if ($script:FileList.SelectedItems.Count -gt 0 -and -not $script:Busy) { $script:FileList.SelectedItems[0].Checked = $true; Open-Editor ([string]$script:FileList.SelectedItems[0].Tag) }
})
$script:OutputCombo.Add_SelectedIndexChanged({
    Reset-DoneRows; Update-MainState
    if (-not $script:Busy) {
        $script:StatusLabel.ForeColor = $script:Muted
        $script:StatusLabel.Text = $(if (Test-JoinMode) { 'Drag the rows by the grip to set the order they join in.' } else { '' })
    }
})
# ticking two or more real files switches the output to One joined file; one or none switches it back to Each file separately
$script:LastMode = 0
$script:FileList.Add_ItemChecked({
    if ($script:Busy) { return }
    $n = @(Get-Included | Where-Object { -not (Test-IsSilence ([string]$_.Tag)) }).Count
    $mode = $(if ($n -ge 2) { 1 } else { 0 })
    if ($mode -ne $script:LastMode) { $script:LastMode = $mode; $script:OutputCombo.SelectedIndex = $mode }
    Update-MainState
})
# the cross at the end of a row removes that row
$script:FileList.Add_MouseUp({
    param($s, $e)
    if ($script:Busy -or $e.Button -ne 'Left') { return }
    $hit = $script:FileList.HitTest($e.Location)
    if ($hit.Item -and $hit.SubItem -and $hit.Item.SubItems.IndexOf($hit.SubItem) -eq 8) {
        [void]$script:Edits.Remove([string]$hit.Item.Tag)
        $script:FileList.Items.Remove($hit.Item)
        Update-MainState
    }
})

# right-click a row to open its folder; the Complete message is also a link to it
$rowMenu = New-Object Windows.Forms.ContextMenuStrip
$showItem = $rowMenu.Items.Add('Show in folder')
$showItem.Add_Click({ Stop-CloseCountdown; Open-OutputFolder })
$script:FileList.ContextMenuStrip = $rowMenu
$script:StatusLabel.Add_Click({ if ($script:StatusLabel.Text -like 'Complete*') { Open-OutputFolder } })
$script:StatusTip = New-Object Windows.Forms.ToolTip
$script:StatusTip.SetToolTip($script:StatusLabel, 'Click a Complete message to open the folder')

$script:Strip.Add_Paint({ param($s, $e) Write-Strip $e.Graphics $s.Width $s.Height })
$script:Strip.Add_MouseDown({
    if ($_.Button -ne 'Left') { return }
    if ($_.Y -le 18) { $script:CueDrag = 'strip'; Set-StripCue $_.X; return }
    foreach ($r in $script:StripRects) {
        if ($_.X -lt $r[0] -or $_.X -ge $r[1]) { continue }
        $tag = $r[2]
        if (Test-IsSilence $tag) { if ($tag -ne $script:GapPath) { $script:GapPath = $tag; Update-GapBox; Update-EditView; $script:Strip.Invalidate() } }
        elseif ($tag -ne $script:EditPath -or $script:GapPath) { Stop-Preview; Update-RowAfterEdit; Open-Editor $tag }
        $e = $script:Edits[$tag]
        $silent = Test-IsSilence $tag
        $mode = $null
        if (-not $silent -and ($_.X - $r[0]) -le 7) { $mode = 'Start' }
        elseif (($r[1] - $_.X) -le 7) { $mode = $(if ($silent) { 'Silence' } else { 'End' }) }
        if ($mode) {
            $sum = 0.0; foreach ($d in $script:StripDurs) { $sum += $d }
            $script:StripPps = $this.Width / [math]::Max(0.001, $sum)
            $script:StripDrag = @{ Mode = $mode; Tag = $tag; X0 = $_.X; Start = [double]$e.Start; End = [double]$e.End; Secs = [double]$e.Secs }
        } else {
            $script:StripDrag = @{ Mode = 'Move'; Tag = $tag; X0 = $_.X; Moved = $false }
        }
        return
    }
})
$script:Strip.Add_MouseMove({
    if ($script:CueDrag -eq 'strip') { Set-StripCue $_.X; return }
    if ($script:StripDrag) {
        $d = $script:StripDrag; $e = $script:Edits[$d.Tag]
        if ($d.Mode -eq 'Move') {
            if (-not $d.Moved -and [math]::Abs($_.X - $d.X0) -lt 6) { return }
            $d.Moved = $true
            $script:Strip.Cursor = [Windows.Forms.Cursors]::SizeAll
            $idx = -1
            foreach ($i in $script:FileList.Items) { if ([string]$i.Tag -eq $d.Tag) { $idx = $i.Index } }
            $to = $idx
            $rects = $script:StripRects
            if ($idx -ge 0 -and $idx -lt ($rects.Count - 1) -and $_.X -gt (($rects[$idx + 1][0] + $rects[$idx + 1][1]) / 2)) { $to = $idx + 1 }
            elseif ($idx -gt 0 -and $_.X -lt (($rects[$idx - 1][0] + $rects[$idx - 1][1]) / 2)) { $to = $idx - 1 }
            if ($to -ne $idx) {
                $item = $script:FileList.Items[$idx]
                $script:FileList.Items.RemoveAt($idx)
                [void]$script:FileList.Items.Insert($to, $item)
                $item.Selected = $true
                Update-MainState
                $script:Strip.Invalidate(); $script:Strip.Update()
            }
            return
        }
        $dx = ($_.X - $d.X0) / $script:StripPps
        $rep = Get-ClipRepeat $d.Tag
        switch ($d.Mode) {
            'Start' { $e.Start = Get-Rounded ([math]::Max(0.0, [math]::Min($e.End - 0.01, $d.Start + $dx / $rep))) 3 }
            'End' { $e.End = Get-Rounded ([math]::Min($e.Secs, [math]::Max($e.Start + 0.01, $d.End + $dx / $rep))) 3 }
            'Silence' {
                $secs = Get-Rounded ([math]::Min(120.0, [math]::Max(0.01, $d.Secs + $dx))) 3
                $e.Secs = $secs; $e.End = $secs
                $script:EditUpdating = $true; $script:SilenceBox.Value = [decimal]$secs; $script:EditUpdating = $false
                foreach ($i in $script:FileList.Items) { if ([string]$i.Tag -eq $d.Tag) { $i.SubItems[5].Text = '{0:0.###} s' -f $secs } }
            }
        }
        Update-EditView
        return
    }
    $near = $false
    foreach ($r in $script:StripRects) {
        if ($_.X -lt $r[0] -or $_.X -ge $r[1]) { continue }
        if (((-not (Test-IsSilence $r[2])) -and ($_.X - $r[0]) -le 7) -or (($r[1] - $_.X) -le 7)) { $near = $true }
    }
    $script:Strip.Cursor = $(if ($_.Y -le 18) { [Windows.Forms.Cursors]::Hand } elseif ($near) { [Windows.Forms.Cursors]::SizeWE } else { [Windows.Forms.Cursors]::SizeAll })
})
$script:Strip.Add_MouseUp({
    $d = $script:StripDrag; $cued = $script:CueDrag
    $script:StripDrag = $null; $script:StripPps = $null
    $script:CueDrag = $null
    if ($cued -and (Test-Playing)) { Start-Preview }
    $script:Strip.Invalidate()
})
$script:AddSilence.Add_Click({
    Stop-Preview; Update-RowAfterEdit
    $tags = @(Get-Included | ForEach-Object { [string]$_.Tag })
    $sel = [array]::IndexOf($tags, $script:EditPath)
    $slots = @(Get-FreePauseSlots $tags)
    if ($slots.Count -eq 0) { return }
    $pick = @($slots | Where-Object { $_ -ge ($sel + 1) })
    $at = $(if ($pick.Count -gt 0) { $pick[0] } else { $slots[0] })
    Open-Editor (Add-SilenceRow 1.0 $at)
})
$script:SilenceBox.Add_ValueChanged({
    if ($script:EditUpdating -or -not $script:GapPath) { return }
    $e = $script:Edits[$script:GapPath]
    $e.Secs = [double]$script:SilenceBox.Value; $e.End = $e.Secs
    foreach ($i in $script:FileList.Items) { if ([string]$i.Tag -eq $script:GapPath) { $i.SubItems[5].Text = '{0:0.###} s' -f $e.Secs } }
    Update-EditView
})
$script:RemoveSilence.Add_Click({
    Stop-Preview
    $target = $script:GapPath
    if (-not $target) {
        $last = @($script:FileList.Items | Where-Object { Test-IsSilence ([string]$_.Tag) } | Select-Object -Last 1)
        if ($last.Count -eq 0) { return }
        $target = [string]$last[0].Tag
    }
    $idx = -1
    foreach ($i in $script:FileList.Items) { if ([string]$i.Tag -eq $target) { $idx = $i.Index } }
    if ($idx -lt 0) { return }
    [void]$script:Edits.Remove($target)
    $script:FileList.Items.RemoveAt($idx)
    $script:GapPath = ''
    Update-MainState
    Open-Editor $script:EditPath
})
$script:SaveClip.Add_Click({ Save-Clip })
$script:EditSaved.Add_Click({ if ($script:EditSaved.Text -like 'Saved*') { Open-OutputFolder } })
$doneEdit.Add_Click({ Stop-Preview; Update-RowAfterEdit; Show-Screen 'Main' })
$script:MainPlay.Add_Click({ if ($script:MainPlay.Text -like '*Stop') { Stop-Preview } else { Start-MainPreview } })
$script:PlayButton.Add_Click({ if ($script:PlayButton.Text -like '*Stop') { Stop-Preview } else { Start-Preview } })
$script:StartMinus.Add_Click({ Move-TrimPoint 'Start' -1 })
$script:StartPlus.Add_Click({ Move-TrimPoint 'Start' 1 })
$script:EndMinus.Add_Click({ Move-TrimPoint 'End' -1 })
$script:EndPlus.Add_Click({ Move-TrimPoint 'End' 1 })
# While a preview is playing, restart it a moment after the volume slider stops moving so dragging stays smooth.
$script:VolTimer = New-Object Windows.Forms.Timer
$script:VolTimer.Interval = 350
$script:VolTimer.Add_Tick({ $script:VolTimer.Stop(); if (Test-Playing) { Start-Preview } })
$script:VolumeBox.Add_ValueChanged({
    if ($script:EditUpdating -or -not $script:Edits[$script:EditPath]) { return }
    $g = [double]($script:VolumeBox.Value - 18)
    $e = $script:Edits[$script:EditPath]
    $e.Norm = $false; $e.Gain = $g; Set-VolumeLabel $g
    if ($script:Strip.Visible) { $script:Strip.Invalidate() }
    if (Test-Playing) { $script:VolTimer.Stop(); $script:VolTimer.Start() }
})
$script:MatchVol.Add_Click({
    $ref = $script:EditPath
    if (Test-IsSilence $ref) { return }
    $refLevel = (Get-ClipPeak $ref) * [math]::Pow(10.0, [double]$script:Edits[$ref].Gain / 20.0)
    foreach ($i in $script:FileList.Items) {
        $t = [string]$i.Tag
        if ((Test-IsSilence $t) -or $t -eq $ref) { continue }
        $db = 20.0 * [math]::Log10($refLevel / (Get-ClipPeak $t))
        $script:Edits[$t].Norm = $false
        $script:Edits[$t].Gain = (Get-Rounded ([math]::Max(-18.0, [math]::Min(18.0, $db))) 1)
    }
    Stop-Preview; Update-EditView
})
$script:ResetTrim.Add_Click({
    Stop-Preview
    foreach ($p in @($script:FileList.Items | Where-Object { Test-IsSilence ([string]$_.Tag) })) { [void]$script:Edits.Remove([string]$p.Tag); $script:FileList.Items.Remove($p) }
    $keep = $script:EditPath
    foreach ($i in $script:FileList.Items) {
        $tag = [string]$i.Tag; $e = $script:Edits[$tag]
        if (-not $e) { continue }
        $e.Start = 0.0; $e.End = $e.Secs; $e.Left = $true; $e.Right = $true; $e.Repeat = 1; $e.Gain = 0.0; $e.Norm = $false
        $script:EditPath = $tag; Update-RowAfterEdit
    }
    $script:Cue = 0.0; $script:JoinRepeat = 1
    if (-not $script:Edits.ContainsKey($keep)) { $keep = [string](@($script:FileList.Items)[0]).Tag }
    Update-MainState
    Open-Editor $keep
})
$trimDown = {
    $e = $script:Edits[$script:EditPath]
    if (-not $e -or $e.Secs -le 0 -or $_.Button -ne 'Left') { return }
    Stop-Preview
    $x0 = $e.Start / $e.Secs * $this.Width; $x1 = $e.End / $e.Secs * $this.Width
    $script:DragWhich = $(if ([math]::Abs($_.X - $x0) -le [math]::Abs($_.X - $x1)) { 'Start' } else { 'End' })
    $script:Dragging = $true
    Move-TrimToX $_.X $this.Width
}
$trimMove = { if ($script:Dragging) { Move-TrimToX $_.X $this.Width } }
$trimUp = { $script:Dragging = $false }
foreach ($c in $script:RangeBar) { $c.Add_MouseDown($trimDown); $c.Add_MouseMove($trimMove); $c.Add_MouseUp($trimUp) }
$script:WavePanel.Cursor = [Windows.Forms.Cursors]::Default
$script:WavePanel.Add_MouseDown({
    $e = $script:Edits[$script:EditPath]
    if (-not $e -or $e.Secs -le 0 -or $_.Button -ne 'Left') { return }
    $x0 = $e.Start / $e.Secs * $this.Width; $x1 = $e.End / $e.Secs * $this.Width
    if ([math]::Abs($_.X - $x0) -le 8 -or [math]::Abs($_.X - $x1) -le 8) {
        Stop-Preview
        $script:DragWhich = $(if ([math]::Abs($_.X - $x0) -le [math]::Abs($_.X - $x1)) { 'Start' } else { 'End' })
        $script:Dragging = $true
        Move-TrimToX $_.X $this.Width
    } elseif ($_.Y -le 20) {
        $script:CueDrag = 'wave'
        Set-CueFromX $_.X $this.Width
    }
})
$script:WavePanel.Add_MouseMove({
    if ($script:Dragging) { Move-TrimToX $_.X $this.Width; return }
    if ($script:CueDrag) { Set-CueFromX $_.X $this.Width; return }
    $e = $script:Edits[$script:EditPath]
    if (-not $e -or $e.Secs -le 0) { return }
    $x0 = $e.Start / $e.Secs * $this.Width; $x1 = $e.End / $e.Secs * $this.Width
    $this.Cursor = $(if ([math]::Abs($_.X - $x0) -le 8 -or [math]::Abs($_.X - $x1) -le 8) { [Windows.Forms.Cursors]::SizeWE } elseif ($_.Y -le 20) { [Windows.Forms.Cursors]::Hand } else { [Windows.Forms.Cursors]::Default })
})
$script:WavePanel.Add_MouseUp({
    $script:Dragging = $false
    if ($script:CueDrag) { $script:CueDrag = $null; if (Test-Playing) { Start-Preview } else { $script:WavePanel.Invalidate() } }
})
$script:RangeBar.Add_Paint({ param($s, $e) Write-RangeBar $e.Graphics $s.Width $s.Height })
$script:ChkLeft.Add_CheckedChanged({
    if ($script:EditUpdating) { return }
    $e = $script:Edits[$script:EditPath]
    if (-not $script:ChkLeft.Checked -and -not $script:ChkRight.Checked -and $e.Ch -ge 2) { $script:EditUpdating = $true; $script:ChkRight.Checked = $true; $script:EditUpdating = $false }
    $e.Left = $script:ChkLeft.Checked; $e.Right = $script:ChkRight.Checked
    $was = ($script:PlayButton.Text -like '*Stop'); Stop-Preview; Update-EditView; if ($was) { Start-Preview }
})
$script:ChkRight.Add_CheckedChanged({
    if ($script:EditUpdating) { return }
    $e = $script:Edits[$script:EditPath]
    if (-not $script:ChkLeft.Checked -and -not $script:ChkRight.Checked) { $script:EditUpdating = $true; $script:ChkLeft.Checked = $true; $script:EditUpdating = $false }
    $e.Left = $script:ChkLeft.Checked; $e.Right = $script:ChkRight.Checked
    $was = ($script:PlayButton.Text -like '*Stop'); Stop-Preview; Update-EditView; if ($was) { Start-Preview }
})

$script:LoopOut.Add_CheckedChanged({
    $script:RepeatBox.Enabled = $script:LoopOut.Checked
    if ($script:EditUpdating) { return }
    $n = $(if ($script:LoopOut.Checked) { [int]$script:RepeatBox.Value } else { 1 })
    if (Test-JoinMode) { $script:JoinRepeat = $n; Update-EditView }
    elseif ($script:Edits[$script:EditPath]) { $script:Edits[$script:EditPath].Repeat = $n; Update-EditView }
    if (Test-Playing) { Start-Preview }
})
$script:RepeatBox.Add_ValueChanged({
    if ($script:EditUpdating -or -not $script:LoopOut.Checked) { return }
    $n = [int]$script:RepeatBox.Value
    if (Test-JoinMode) { $script:JoinRepeat = $n; Update-EditView }
    elseif ($script:Edits[$script:EditPath]) { $script:Edits[$script:EditPath].Repeat = $n; Update-EditView }
})
$form.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq 'Escape') {
        if ($script:EditPanel.Visible) { Stop-Preview; Update-RowAfterEdit; Show-Screen 'Main' } elseif ($script:SettingsPanel.Visible) { Show-Screen 'Main' } elseif (-not $script:Busy) { $form.Close() }
    }
})
$form.Add_FormClosing({
    param($s, $e)
    if ($script:Busy) { $e.Cancel = $true; return }
    Stop-Preview
    if ($form.WindowState -eq 'Normal') { $script:Config.WindowX = $form.Location.X; $script:Config.WindowY = $form.Location.Y }
    Save-Config
})
# Shows the notice box; it closes itself after 10 seconds, and a click inside it (other than OK) stops the countdown.
function Show-Notice {
    param([string]$Text)
    $dlg = New-Object Windows.Forms.Form
    $dlg.Text = $script:AppName; $dlg.StartPosition = 'CenterParent'; $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.ShowInTaskbar = $false
    $dlg.ClientSize = New-Object Drawing.Size(480, 360); $dlg.BackColor = $script:Back; $dlg.Font = $script:Font
    $box = New-Object Windows.Forms.TextBox
    $box.Multiline = $true; $box.ReadOnly = $true; $box.ScrollBars = 'Vertical'; $box.BackColor = [Drawing.Color]::White
    $box.SetBounds(12, 12, 456, 292); $box.Text = $Text; $box.BorderStyle = 'FixedSingle'
    $script:NoticeOk = New-FlatButton 'OK (10)' 368 316 100 -H 32 -Primary
    $script:NoticeDlg = $dlg; $script:NoticeLeft = 10
    $script:NoticeTimer = New-Object Windows.Forms.Timer
    $script:NoticeTimer.Interval = 1000
    $script:NoticeTimer.Add_Tick({
        $script:NoticeLeft--
        if ($script:NoticeLeft -le 0) { $script:NoticeTimer.Stop(); $script:NoticeDlg.Close() } else { $script:NoticeOk.Text = 'OK (' + $script:NoticeLeft + ')' }
    })
    $stop = { if ($script:NoticeTimer.Enabled) { $script:NoticeTimer.Stop(); $script:NoticeOk.Text = 'OK' } }
    $dlg.Add_MouseDown($stop); $box.Add_MouseDown($stop)
    $script:NoticeOk.Add_Click({ $script:NoticeTimer.Stop(); $script:NoticeDlg.Close() })
    $dlg.Controls.AddRange(@($box, $script:NoticeOk))
    $dlg.AcceptButton = $script:NoticeOk
    $script:NoticeTimer.Start()
    [void]$dlg.ShowDialog($form)
    $script:NoticeTimer.Dispose(); $dlg.Dispose()
}

$form.Add_Shown({
    Update-FfmpegStatus
    Update-OptionHint
    if ($Files) { Add-InputFiles $Files }
    Update-MainState
    if ($script:InstallNote) {
        $text = $(if ($script:InstallNote.Kind -eq 'installed') { 'Media Convert is installed. A Desktop shortcut and a Start menu entry were added.' }
                  else { ('Media Convert was upgraded from v{0} to v{1}.{3}{3}What is new:{3}- {2}' -f $script:InstallNote.From, $script:Version, ($script:Changes -join ([Environment]::NewLine + '- ')), [Environment]::NewLine) })
        Show-Notice $text
    }
})

$script:Ffmpeg = Get-FfmpegInfo
Initialize-Selection
Update-MainState
[void][Windows.Forms.Application]::Run($form)
