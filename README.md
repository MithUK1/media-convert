# Media Convert

Turn MP3 and MP4 files into WAV with one drop, using the audio decoders built into Windows. Made for Microsoft Teams auto attendant greetings, call queue messages and desk phone ringtones.

Drop `welcome.mp3` on the window, press **Convert**, and `welcome.wav` appears next to it.

## What it does

- Converts between WAV, MP3, MP4 (audio), M4A, M4R, WMA, FLAC, OGG, AAC, AIFF and OPUS. Video files (MOV, MKV, AVI, WEBM) work as sources, using the audio track.
- WAV output uses the decoders built into Windows. Every other output type uses ffmpeg, which Settings can detect and install for you.
- A file can be converted to its own type to change sample rate, channels or bitrate. The new file gets a number, for example `song (1).mp3`, and the original is never changed or deleted.
- Saves each result in the same folder as the original, with the same name and the new extension.
- Pick files with **Add files**, or drag them (or whole folders) onto the window. The list shows each file's format, sample rate, channels, quality (bit depth or bitrate), length and size as soon as it is added, with the result in the Status column.
- Without ffmpeg, anything that needs it is greyed out in the lists and cannot be chosen.
- **Tick boxes** choose which files are converted, played or joined (new files start unticked); **Status** reads Ready, Edited (trims, volume, loop or gaps), Saved or Joined, and the cross at the end of a row removes it; drag a row by its grip to reorder. **Edit** opens the selected file. Click the green **Complete** message (or right-click a row and choose **Show in folder**) to open the folder holding the result.
- The dropdown at the top right chooses **Each file separately** or **One joined file** (available when two or more files are ticked; ticking two or more switches it to joined, one or none back to separate).
- Warns when a Teams-format WAV is over the 5 MB limit.

## Install

Requirements: Windows 10 or 11 with Windows PowerShell 5.1 (already included). No extra software, no admin rights.

1. Download `MediaConvert.ps1` (and `Media Convert.lnk` if you want the shortcut).
2. Double-click `Media Convert.lnk`, or right-click `MediaConvert.ps1` and choose **Run with PowerShell**.

If Windows blocks the script, right-click the file, choose **Properties** and tick **Unblock**.

## Using it

1. Drop files onto the window, or press **Add files**.
2. Choose a **Format** (see below).
3. Press **Convert** (or **Join and convert**). Each row shows its result, and **Complete** appears in green when everything is done. The window then closes after a few seconds unless you click it or turn this off in Settings.

Files can also be passed on the command line: `powershell.exe -STA -File MediaConvert.ps1 "C:\path\file.mp3"`.

### Use cases

Pick a use case and the output type and every option are set for you. Change any option (or the output type) and the use case switches to Custom.

| Use case | Output | Why |
|---|---|---|
| Phone system, Teams greeting or ringtone (default) | WAV, 16-bit PCM, mono, 8 kHz | Teams greetings and desk phone ringtones, about 1 MB per minute. |
| Teams greeting, clearer speech | WAV, 16-bit PCM, mono, 16 kHz | Better voice quality, about 1.9 MB per minute. |
| VoIP or PBX system | WAV, u-law, mono, 8 kHz | Asterisk, 3CX and similar. Not for Teams. |
| iPhone ringtone | M4R, 128 kbps, stereo, 44.1 kHz | iOS plays ringtones up to 40 seconds. |
| Android ringtone or alert | MP3, 128 kbps, stereo, 44.1 kHz | Ringtones, alarms and notification sounds. |
| Speech recognition or transcription | WAV, 16-bit PCM, mono, 16 kHz | What most speech-to-text tools expect. |
| Podcast or voice recording | MP3, 64 kbps, mono, 44.1 kHz | Clear voice at a small size. |
| Music for a phone or player | MP3, 192 kbps, stereo, 44.1 kHz | Plays everywhere. |
| Music archive | FLAC, 16-bit, stereo, 44.1 kHz | Lossless, about half the size of WAV. |
| Music, CD quality | WAV, 16-bit PCM, stereo, 44.1 kHz | Burning or editing. |
| Video editing or studio work | WAV, 24-bit PCM, stereo, 48 kHz | Video editors and audio software. |
| Web audio or streaming | OPUS, 96 kbps, stereo, 48 kHz | Small, high quality, plays in modern browsers. |

Options: encoding (16-bit PCM, 8, 24 and 32-bit PCM, 32-bit float, A-law, u-law for WAV; 16 or 24-bit for FLAC; 8, 16 or 24-bit for AIFF) or bitrate (32 to 320 kbps) for the other types, channels (mono, stereo or same as original), and sample rate (8 kHz to 96 kHz or same as original). PCM WAV is made by Windows itself; everything else uses ffmpeg.
### Edit, trim and join

The top of the Edit screen shows the file and the output it will make, with a note in amber when an option cannot improve the sound (a higher sample rate, stereo from a mono file, or more bits or kbps than the original). The bottom row is the same on both screens: the blue action button (**Convert**, **Join and convert** or **Save clip**) then a green **Play**, which turns red and reads **Stop** while playing. **Save clip** saves the file with its trim, channel pick, volume and loop as a new numbered file next to the original (name (clip 1), name (clip 2)), using the output options from the main screen, and confirms the save under the controls. Click the confirmation to open the folder. Use it to chop one long file into several. **Help** sits beside **Close**, and **Reset** is above them on the right. With a mono output, ticking both L and R mixes the two channels into one; untick one to use a single channel.

Select a file and click Edit to see its waveform (one lane for mono, two for stereo). Tick Left and/or Right to choose which channels go into the output. Drag the green (start) and red (stop) markers on the waveform or the bar under it, or use the - and + buttons beside Start and Stop, which move by the Nudge by amount (0.5 ms up to 1 second). A time ruler runs along the top of the waveform with the total length at the right end, and each marker shows its exact time. Play hears the current selection and Reset puts everything back to the whole file. Tick Loop output and set how many times (2 to 99, default 2) to repeat the selection; Play and the saved file both use that exact count.

On the main screen, Play previews the output as it will be saved (the selected file, or all ticked files when One joined file is chosen). Choose One joined file to combine the ticked files, in list order (drag the rows by the grip to reorder), into a single output named after the first file. The files can be different formats; each keeps its own trim and channel choices. When joining, Edit shows every file and gap in order as one long waveform with a time ruler and the total length. Click a block to edit it, and drag a block left or right to move it in the order (files and gaps alike); drag its green or red edge to trim it, or the amber edge of a gap block to stretch it. Play plays the whole joined track from start to finish with a moving playhead. Volume (a stepped slider, -12 to +12 dB, original in the middle) applies to the clip being edited, and Match to selected clip sets every other clip to the same peak level as the selected clip. When joining, Loop output repeats the whole joined track. Click or drag on the time ruler (above the waveform or the timeline) to move the play position; Play starts from there. Reset returns every clip on the page to its untouched state and removes gaps. The Gap - and + buttons add or remove a spacer between files (one slot before the first clip and one after each clip, so 2 clips allow 3 gaps; - is greyed with no gaps, + is greyed when every slot has one). Click a gap on the timeline to select it: the controls below stay on the last clip, and the gap length appears in the top bar (type it, use the arrows, or drag the amber edge of the gap). Play includes the gaps. Times and totals show three decimals.

### What Teams accepts

From Microsoft's documentation for auto attendant and call queue audio files (`Import-CsOnlineAudioFile`):

- WAV: uncompressed linear PCM, 8, 16 or 32-bit, mono or stereo.
- MP3, and WMA (mono only; Microsoft is dropping WMA support from 1 November 2026).
- The file must be 5 MB or smaller.
- Microsoft does not publish a sample rate or length limit. 16 kHz mono 16-bit PCM is a safe, widely accepted choice.

Microsoft does not publish a file format for Teams ringtones. Custom ringtones for Teams desk phones are set by the phone maker, so check your handset's guide. Most handsets expect a small mono 16-bit WAV, which the 8 kHz format provides.

## Settings

Press **Settings** on the main screen. Options are in this order:

| Setting | What it does |
|---|---|
| Remember last used settings | On by default. The app reopens with the last use case, output type and options. |
| Default use case | The use case at start-up when remembering is off. |
| If the converted file already exists | Ask each time, replace it, or keep both (adds a number). |
| Save converted files to | Pick a folder with **Browse** to send every result there instead of next to the original. **Clear** goes back to saving beside each original. |
| Close the app after Complete | Off by default. When ticked, the seconds box (5 by default) sets the delay. A click anywhere cancels the countdown. |
| ffmpeg | Shows whether ffmpeg is installed and its version, with an **Install ffmpeg** button (runs winget install Gyan.FFmpeg) when it is missing. |

**Save** is bottom left. **Open settings file**, **Open log** and **Reset** (restore defaults, or remove all app data) sit at the bottom of the settings card. **Help** opens this page and **Close** goes back. On the main screen the bottom right button is **Exit**; the Edit screen also says **Close**, which keeps your edits and returns to the main screen; they are used when you convert.

## Where things are stored

`%LOCALAPPDATA%\MediaConvert\config.json` for settings and `MediaConvert.log` for the log (last 500 lines). Nothing else is written, and converted files go only next to the originals.

## Privacy

Everything happens on your PC. Nothing is sent anywhere, there are no accounts and no tracking.

## Troubleshooting

- **No audio track found**: the file has no sound, or Windows has no decoder for it. Try another source file.
- **Windows cannot decode the audio in this file**: the codec is not built into Windows. Convert it to MP3 or MP4 (AAC) first.
- **Over the 5 MB Teams limit**: pick the 8 kHz format, or use a shorter clip.
- **Nothing happens when launched**: unblock the script (Properties, Unblock) and run it again.

## Build from source

There is nothing to build. `MediaConvert.ps1` is the whole app. The decoder bridge is a small C# class compiled by PowerShell when the app starts.

```
MediaConvert.ps1   the app
tests\             Test-Convert.ps1 converts synthetic MP3 and MP4 files with every format
docs\              notes
```

Run the test with `powershell.exe -STA -File tests\Test-Convert.ps1` (needs `ffmpeg` on the PATH only to make the test files).

## Licence

MIT, see `LICENSE`.

## Install and upgrade

The first run installs the app for the current user (no admin rights) into the local app data folder, adds a Desktop shortcut and a Start menu entry with the app icon, and remembers the window position, including on a second monitor. Running a newer copy upgrades the installed one and says what changed. An older copy never downgrades. Installing ffmpeg from Settings also adds it to the user PATH if winget has not.
