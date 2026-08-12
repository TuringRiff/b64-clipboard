# b64-clipboard

Base64 encode/decode for the Windows clipboard. Copy something, hit a launcher keyword, paste the result.

[中文文档](README.zh-CN.md)

Direction is detected automatically. Unlike naive tools, it won't wreck your clipboard: plain text that merely *looks* like Base64 gets encoded rather than decoded into garbage.

## Requirements

Windows PowerShell 5.1 or PowerShell 7. No dependencies — just drop `b64.ps1` somewhere.

## Usage

```powershell
# Clipboard mode: read clipboard -> process -> write back -> show dialog
.\b64.ps1                     # auto-detect direction
.\b64.ps1 -Mode Decode        # force decode
.\b64.ps1 -Quiet              # no dialog

# Filter mode: given input, result goes to the pipeline, clipboard untouched
'SGVsbG8=' | .\b64.ps1                    # -> Hello
.\b64.ps1 -Text 'hi' -Mode Encode         # -> aGk=

# Restore binary data losslessly
.\b64.ps1 -Text $b64 -Mode Decode -OutFile image.png
```

| Parameter | Description |
| --- | --- |
| `-Text` | Input text. Pipeline and positional. Omit to use the clipboard |
| `-Mode` | `Auto` (default) / `Decode` / `Encode`, case-insensitive |
| `-OutFile` | Write decoded bytes to a file, binary-safe |
| `-FallbackEncoding` | Used when strict UTF-8 fails. Default `GB18030`. **`-Mode Decode` only** |
| `-PassThru` | In clipboard mode, also emit the result to the pipeline |
| `-Quiet` | Suppress dialogs, and skip loading WinForms entirely |

`-WhatIf`, `-Verbose` and other common parameters work. `-Verbose` prints why Auto picked its direction. Exit code is `0` on success, `1` on failure. Full docs: `Get-Help .\b64.ps1 -Full`.

## Launcher setup (Listary, etc.)

Target `powershell.exe`, or `pwsh.exe` for roughly 2x faster startup. Arguments:

```
-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\path\to\b64.ps1"
```

Three keywords work well: `b64` (auto), `b64d` (append `-Mode Decode`), `b64e` (append `-Mode Encode`).

## How auto-detection works

Input is decoded only if it is valid Base64 **and** the decoded bytes are genuinely text — no control characters, and decodable as strict UTF-8 or via a detected BOM/UTF-16. Anything else gets encoded.

That's why `test`, `12345678` and `abcdefghijklmnopqrst` are encoded: all three are valid Base64 on paper, but decode to garbage.

Auto mode deliberately never applies `-FallbackEncoding`. Encodings like GB18030 "successfully" decode any byte sequence, which would render the text check meaningless.

Decoding recognises UTF-8/16/32 BOMs and sniffs BOM-less UTF-16 from its null-byte distribution, so `powershell -EncodedCommand` payloads decode directly:

```powershell
PS> .\b64.ps1 -Text 'RwBlAHQALQBQAHIAbwBjAGUAcwBzAA==' -Mode Decode
Get-Process
```

## b64.ps1 must stay UTF-8 with BOM

Without a BOM, Windows PowerShell 5.1 reads the file as ANSI. Under CP1252 the UTF-8 bytes of the script's non-ASCII strings become curly quotes, which PowerShell accepts as string delimiters — so the script fails to parse outright rather than just showing mojibake. Choose "UTF-8 with BOM" when saving; `.\Invoke-Test.ps1` checks this.

## Notes

- Very short strings (~4 bytes) can be ambiguous. Use `b64d` / `b64e` to be explicit.
- BOM-less UTF-16 sniffing needs some ASCII in the content; pure non-ASCII UTF-16 without a BOM falls through to the fallback encoding.
- Encoding preserves the input exactly, including a trailing newline.
- If the clipboard holds an image or files rather than text, the script reports it and exits without touching anything.

## Testing

```powershell
.\Invoke-Test.ps1                      # both PowerShell hosts
Invoke-Pester -Path .\b64.Tests.ps1    # current host only
```

48 cases covering round trips, auto-detection both ways, BOM handling, pipeline, exit codes, binary restore and `-WhatIf`. Requires Pester 5+. The suite restores your clipboard when it finishes.

## License

[MIT](LICENSE)
