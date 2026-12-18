#Requires -Version 5.1

<#
.SYNOPSIS
    Base64 编解码工具，默认读写剪贴板，也可当作管道过滤器使用。

.DESCRIPTION
    两种工作模式，取决于有没有给输入：

    - 剪贴板模式（不带 -Text、也没有管道输入）：读剪贴板 -> 处理 -> 写回剪贴板 -> 弹窗提示。
      这是配合 Listary 等启动器的用法。
    - 过滤器模式（给了 -Text 或管道输入）：结果输出到管道，不碰剪贴板，不弹窗。

    Auto 方向判定不只看字符集，还要求解码结果确实像文本，判不准就当普通文本去编码，
    因此不会把剪贴板内容换成乱码。详见 .NOTES。

    解码时按 BOM 识别 UTF-8 / UTF-16 / UTF-32；无 BOM 时先试严格 UTF-8，
    再用空字节分布探测 UTF-16（powershell.exe -EncodedCommand 的载荷就是 UTF-16LE）。

.PARAMETER Text
    要处理的文本。省略时读取剪贴板。支持管道输入。

.PARAMETER Mode
    处理方向：Auto（默认）、Decode、Encode。

.PARAMETER OutFile
    把解码结果按原始字节写入文件，可无损还原图片、压缩包等二进制内容。
    指定后不写剪贴板。仅 Decode / Auto 判定为解码时有效。

.PARAMETER FallbackEncoding
    严格 UTF-8 解码失败时的兜底编码，默认 GB18030。
    仅 -Mode Decode 生效；Auto 模式绝不兜底，理由见 .NOTES。

.PARAMETER PassThru
    剪贴板模式下，把结果同时写到管道。

.PARAMETER Quiet
    不弹任何提示框。剪贴板模式下用它可以省掉加载 WinForms 的开销。

.INPUTS
    System.String。可从管道接收要处理的文本。

.OUTPUTS
    System.String。过滤器模式下输出处理结果；剪贴板模式下仅在 -PassThru 时输出。

.EXAMPLE
    .\b64.ps1

    读剪贴板，自动判断方向，结果写回剪贴板并弹窗。

.EXAMPLE
    .\b64.ps1 -Mode Decode -Quiet

    强制解码，静默运行。适合配 Listary 关键字。

.EXAMPLE
    'SGVsbG8=' | .\b64.ps1

    输出 Hello。管道模式不影响剪贴板。

.EXAMPLE
    .\b64.ps1 -Text $b64 -Mode Decode -OutFile .\image.png

    把 Base64 还原成二进制文件。

.EXAMPLE
    Get-Content payload.txt -Raw | .\b64.ps1 -Mode Encode

    把文件内容编码成 Base64 输出到管道。

.NOTES
    必须保存为 UTF-8 with BOM
    ------------------------------
    Windows PowerShell 5.1 读取无 BOM 文件时按系统 ANSI 代码页解析。CP1252 下中文字符的
    UTF-8 字节会变成智能引号——'的'(E7 9A 84) 的 0x84 变成 U+201E，'。'(E3 80 82) 的 0x82
    变成 U+201A，而 PowerShell 分词器把这两个字符当作合法的字符串定界符。后果不是显示乱码，
    是整个脚本无法解析。改完用 readme 里的命令校验。

    Auto 判定规则
    ------------------------------
    同时满足才走解码，否则一律编码：
      1. 剥离空白后只含 Base64 字符集，长度 >= 4 且能补齐成 4 的倍数
      2. FromBase64String 成功且结果非空
      3. 能按 BOM / UTF-16 探测 / 严格 UTF-8 解出文本（不使用 FallbackEncoding）
      4. 结果不含控制字符（Tab/CR/LF 除外）和 U+FFFD

    第 3 条不兜底是关键。GB18030 之类的编码对任意字节序列都能"解码成功"，用它兜底会让
    第 4 条形同虚设，误判内容会被洗成乱码写回剪贴板。

.LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.management/get-clipboard
#>

[CmdletBinding(SupportsShouldProcess)]
[OutputType([string])]
param(
    [Parameter(Position = 0, ValueFromPipeline)]
    [AllowEmptyString()]
    [string[]]$Text,

    [Parameter()]
    [ValidateSet('Auto', 'Decode', 'Encode')]
    [string]$Mode = 'Auto',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$OutFile,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$FallbackEncoding = 'GB18030',

    [Parameter()]
    [switch]$PassThru,

    [Parameter()]
    [switch]$Quiet
)

begin {
    Set-StrictMode -Version 3.0
    $ErrorActionPreference = 'Stop'

    $script:PreviewLimit = 300
    $script:MinBase64Length = 4
    # 除 Tab/CR/LF 外的 C0 控制字符、DEL、以及 Unicode 替换字符
    $script:ImplausibleTextPattern = '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F\uFFFD]'
    $script:WinFormsLoaded = $false
    $script:CodePagesRegistered = $false

    function Show-Notification {
        <#
        .SYNOPSIS
            弹一个消息框。WinForms 按需加载，-Quiet 时完全不加载。
        #>
        [CmdletBinding()]
        [OutputType([void])]
        param(
            [Parameter(Mandatory)]
            [string]$Message,

            [Parameter()]
            [ValidateSet('Information', 'Warning', 'Error')]
            [string]$Icon = 'Information'
        )

        if (-not $script:WinFormsLoaded) {
            try {
                Add-Type -AssemblyName System.Windows.Forms
                $script:WinFormsLoaded = $true
            } catch {
                Write-Warning $Message
                return
            }
        }

        # Listary 用 -WindowStyle Hidden 启动时进程没有前台窗口，
        # 直接弹 MessageBox 可能被压在其他窗口后面，需要一个置顶的隐形 owner。
        $owner = New-Object System.Windows.Forms.Form
        try {
            $owner.StartPosition = 'Manual'
            $owner.Left = -4000
            $owner.Top = -4000
            $owner.Width = 1
            $owner.Height = 1
            $owner.ShowInTaskbar = $false
            $owner.TopMost = $true
            $owner.Show()
            [void][System.Windows.Forms.MessageBox]::Show($owner, $Message, 'Base64', 'OK', $Icon)
        } finally {
            $owner.Dispose()
        }
    }

    function Get-NormalizedBase64 {
        <#
        .SYNOPSIS
            归一化 Base64：剥空白、还原 URL-safe 变体、补齐填充。不合法返回 $null。
        #>
        [CmdletBinding()]
        [OutputType([string])]
        param(
            [Parameter(Mandatory)]
            [AllowEmptyString()]
            [string]$Value
        )

        $normalized = ($Value -replace '\s', '').Replace('-', '+').Replace('_', '/')
        if ($normalized.Length -lt $script:MinBase64Length) { return $null }
        if ($normalized -notmatch '^[A-Za-z0-9+/]+={0,2}$') { return $null }

        $padding = (4 - $normalized.Length % 4) % 4
        # 长度模 4 余 1 需要补 3 个 '='，不存在这样的合法 Base64
        if ($padding -eq 3) { return $null }
        if ($padding -gt 0) { $normalized = $normalized.PadRight($normalized.Length + $padding, '=') }

        return $normalized
    }

    function Resolve-ByteEncoding {
        <#
        .SYNOPSIS
            按 BOM 或空字节分布识别字节串的文本编码。识别不出返回 $null。
        #>
        [CmdletBinding()]
        [OutputType([psobject])]
        param(
            [Parameter(Mandatory)]
            [AllowEmptyCollection()]
            [byte[]]$Byte
        )

        # UTF-32LE 的 BOM 以 UTF-16LE 的 BOM 开头，必须先匹配长的
        $candidates = @(
            @{ Name = 'UTF-32LE'; Bom = @(0xFF, 0xFE, 0x00, 0x00); Encoding = [System.Text.UTF32Encoding]::new($false, $true, $true) }
            @{ Name = 'UTF-32BE'; Bom = @(0x00, 0x00, 0xFE, 0xFF); Encoding = [System.Text.UTF32Encoding]::new($true, $true, $true) }
            @{ Name = 'UTF-8';    Bom = @(0xEF, 0xBB, 0xBF);       Encoding = [System.Text.UTF8Encoding]::new($true, $true) }
            @{ Name = 'UTF-16LE'; Bom = @(0xFF, 0xFE);             Encoding = [System.Text.UnicodeEncoding]::new($false, $true, $true) }
            @{ Name = 'UTF-16BE'; Bom = @(0xFE, 0xFF);             Encoding = [System.Text.UnicodeEncoding]::new($true, $true, $true) }
        )

        foreach ($candidate in $candidates) {
            $bom = $candidate.Bom
            if ($Byte.Length -lt $bom.Length) { continue }
            $matched = $true
            for ($i = 0; $i -lt $bom.Length; $i++) {
                if ($Byte[$i] -ne $bom[$i]) { $matched = $false; break }
            }
            if ($matched) {
                return [pscustomobject]@{
                    Name           = $candidate.Name
                    Encoding       = $candidate.Encoding
                    PreambleLength = $bom.Length
                }
            }
        }

        # 无 BOM 的 UTF-16 探测：合法 UTF-8 文本永远不含 0x00，而 UTF-16 编码的 ASCII
        # 每两字节就带一个 0x00。powershell.exe -EncodedCommand 的载荷正是这种。
        if ($Byte.Length -ge 4 -and $Byte.Length % 2 -eq 0) {
            $pairCount = [int]($Byte.Length / 2)
            $threshold = [Math]::Max(1, [int]($pairCount * 0.25))
            $zeroAtEven = 0
            $zeroAtOdd = 0
            for ($i = 0; $i -lt $Byte.Length; $i += 2) {
                if ($Byte[$i] -eq 0) { $zeroAtEven++ }
                if ($Byte[$i + 1] -eq 0) { $zeroAtOdd++ }
            }
            if ($zeroAtEven -eq 0 -and $zeroAtOdd -ge $threshold) {
                return [pscustomobject]@{
                    Name           = 'UTF-16LE'
                    Encoding       = [System.Text.UnicodeEncoding]::new($false, $false, $true)
                    PreambleLength = 0
                }
            }
            if ($zeroAtOdd -eq 0 -and $zeroAtEven -ge $threshold) {
                return [pscustomobject]@{
                    Name           = 'UTF-16BE'
                    Encoding       = [System.Text.UnicodeEncoding]::new($true, $false, $true)
                    PreambleLength = 0
                }
            }
        }

        return $null
    }

    function Test-PlausibleText {
        <#
        .SYNOPSIS
            判断解码结果像不像人类可读文本。
        #>
        [CmdletBinding()]
        [OutputType([bool])]
        param(
            [Parameter(Mandatory)]
            [AllowEmptyString()]
            [string]$Value
        )

        if ($Value.Length -eq 0) { return $false }
        return $Value -notmatch $script:ImplausibleTextPattern
    }

    function ConvertFrom-Base64 {
        <#
        .SYNOPSIS
            尝试解码。返回结果对象，永不抛异常，由调用方按 Success 决定后续。
        .OUTPUTS
            psobject: Success / Reason / Text / Byte / EncodingName
        #>
        [CmdletBinding()]
        [OutputType([psobject])]
        param(
            [Parameter(Mandatory)]
            [AllowEmptyString()]
            [string]$Value,

            # 兜底编码名。留空表示不兜底（Auto 判定用）。
            [Parameter()]
            [AllowEmptyString()]
            [string]$FallbackEncodingName = '',

            # 要求解码结果像文本，否则判定失败（Auto 判定用）。
            [Parameter()]
            [switch]$RequirePlausibleText,

            # 仅解码出原始字节数组，跳过文本编码探测与字符串转换（-Mode Decode -OutFile 用）。
            [Parameter()]
            [switch]$BytesOnly
        )

        $fail = {
            param([string]$Because)
            [pscustomobject]@{
                Success = $false; Reason = $Because
                Text = $null; Byte = $null; EncodingName = $null
            }
        }

        $normalized = Get-NormalizedBase64 -Value $Value
        if ($null -eq $normalized) { return & $fail '内容不是合法的 Base64' }

        try {
            $bytes = [Convert]::FromBase64String($normalized)
        } catch {
            return & $fail 'Base64 解码失败'
        }
        if ($bytes.Length -eq 0) { return & $fail 'Base64 解码结果为空' }

        if ($BytesOnly) {
            return [pscustomobject]@{
                Success = $true; Reason = $null
                Text = $null; Byte = $bytes; EncodingName = $null
            }
        }

        $decodedText = $null
        $encodingName = $null

        $detected = Resolve-ByteEncoding -Byte $bytes
        if ($null -ne $detected) {
            try {
                $decodedText = $detected.Encoding.GetString(
                    $bytes, $detected.PreambleLength, $bytes.Length - $detected.PreambleLength)
                $encodingName = $detected.Name
            } catch {
                $decodedText = $null
            }
        }

        if ($null -eq $decodedText) {
            try {
                $decodedText = ([System.Text.UTF8Encoding]::new($false, $true)).GetString($bytes)
                $encodingName = 'UTF-8'
            } catch {
                if ([string]::IsNullOrEmpty($FallbackEncodingName)) {
                    return & $fail '解码结果不是有效的 UTF-8 文本'
                }
                try {
                    if (-not $script:CodePagesRegistered) {
                        $providerType = 'System.Text.CodePagesEncodingProvider' -as [type]
                        if ($null -ne $providerType) {
                            [System.Text.Encoding]::RegisterProvider($providerType::Instance)
                        }
                        $script:CodePagesRegistered = $true
                    }
                    $decodedText = [System.Text.Encoding]::GetEncoding($FallbackEncodingName).GetString($bytes)
                    $encodingName = $FallbackEncodingName
                } catch {
                    return & $fail "兜底编码 '$FallbackEncodingName' 不可用"
                }
            }
        }

        if ($RequirePlausibleText -and -not (Test-PlausibleText -Value $decodedText)) {
            return & $fail '解码结果不像文本'
        }

        return [pscustomobject]@{
            Success = $true; Reason = $null
            Text = $decodedText; Byte = $bytes; EncodingName = $encodingName
        }
    }

    function ConvertTo-Base64 {
        <#
        .SYNOPSIS
            按 UTF-8 编码成标准 Base64。
        #>
        [CmdletBinding()]
        [OutputType([string])]
        param(
            [Parameter(Mandatory)]
            [AllowEmptyString()]
            [string]$Value
        )

        return [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($Value))
    }

    function Invoke-Base64Conversion {
        <#
        .SYNOPSIS
            按 Mode 决定方向并执行。这是全脚本唯一的方向决策点。
        .OUTPUTS
            psobject: Action('Decoded'/'Encoded') / Text / Byte / EncodingName
        #>
        [CmdletBinding()]
        [OutputType([psobject])]
        param(
            [Parameter(Mandatory)]
            [AllowEmptyString()]
            [string]$Value,

            [Parameter(Mandatory)]
            [ValidateSet('Auto', 'Decode', 'Encode')]
            [string]$Direction,

            [Parameter(Mandatory)]
            [ValidateNotNullOrEmpty()]
            [string]$FallbackEncodingName,

            [Parameter()]
            [switch]$BytesOnly
        )

        if ($Direction -eq 'Encode') {
            return [pscustomobject]@{
                Action = 'Encoded'
                Text = ConvertTo-Base64 -Value $Value
                Byte = $null
                EncodingName = 'UTF-8'
            }
        }

        if ($Direction -eq 'Decode') {
            $result = ConvertFrom-Base64 -Value $Value -FallbackEncodingName $FallbackEncodingName -BytesOnly:$BytesOnly
            if (-not $result.Success) { throw $result.Reason }
            return [pscustomobject]@{
                Action = 'Decoded'
                Text = $result.Text
                Byte = $result.Byte
                EncodingName = $result.EncodingName
            }
        }

        # Auto：不兜底、要求结果像文本，判不准就编码
        $probe = ConvertFrom-Base64 -Value $Value -RequirePlausibleText
        if ($probe.Success) {
            Write-Verbose "Auto 判定为解码（$($probe.EncodingName)）"
            return [pscustomobject]@{
                Action = 'Decoded'
                Text = $probe.Text
                Byte = $probe.Byte
                EncodingName = $probe.EncodingName
            }
        }

        Write-Verbose "Auto 判定为编码（$($probe.Reason)）"
        return [pscustomobject]@{
            Action = 'Encoded'
            Text = ConvertTo-Base64 -Value $Value
            Byte = $null
            EncodingName = 'UTF-8'
        }
    }

    $inputBuffer = New-Object System.Collections.Generic.List[string]
}

process {
    if ($PSBoundParameters.ContainsKey('Text') -and $null -ne $Text) {
        foreach ($item in $Text) { $inputBuffer.Add($item) }
    }
}

end {
    $useClipboard = ($inputBuffer.Count -eq 0)

    try {
        if ($useClipboard) {
            $source = Get-Clipboard -Raw
            if ([string]::IsNullOrWhiteSpace($source)) {
                if (-not $Quiet) {
                    Show-Notification -Message '剪贴板是空的，或者里面不是文本。' -Icon Warning
                }
                exit 1
            }
            $sourceList = @($source)
        } else {
            $sourceList = $inputBuffer.ToArray()
        }

        $bytesOnly = $PSBoundParameters.ContainsKey('OutFile') -and ($Mode -eq 'Decode')
        $results = foreach ($source in $sourceList) {
            Invoke-Base64Conversion -Value $source -Direction $Mode -FallbackEncodingName $FallbackEncoding -BytesOnly:$bytesOnly
        }
        $results = @($results)

        if ($PSBoundParameters.ContainsKey('OutFile')) {
            $target = $results[0]
            if ($target.Action -ne 'Decoded') {
                throw '-OutFile 只能用于解码方向，请显式指定 -Mode Decode'
            }
            $resolved = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OutFile)
            if ($PSCmdlet.ShouldProcess($resolved, '写入解码后的字节')) {
                [System.IO.File]::WriteAllBytes($resolved, $target.Byte)
            }
            if ($useClipboard -and -not $Quiet) {
                Show-Notification -Message "已解码并写入文件：`n`n$resolved"
            }
            return
        }

        if ($useClipboard) {
            $result = $results[0]
            if ([string]::IsNullOrEmpty($result.Text)) {
                throw '处理结果为空'
            }
            if ($PSCmdlet.ShouldProcess('剪贴板', '写入处理结果')) {
                Set-Clipboard -Value $result.Text
            }

            if (-not $Quiet) {
                $verb = if ($result.Action -eq 'Decoded') { '已解码' } else { '已编码' }
                $preview = if ($result.Text.Length -gt $script:PreviewLimit) {
                    $result.Text.Substring(0, $script:PreviewLimit) + '...'
                } else {
                    $result.Text
                }
                Show-Notification -Message "$verb 并已写回剪贴板：`n`n$preview"
            }
            if ($PassThru) { $result.Text }
        } else {
            foreach ($result in $results) { $result.Text }
        }
    } catch {
        if ($useClipboard) {
            if (-not $Quiet) {
                Show-Notification -Message "处理失败：$($_.Exception.Message)" -Icon Error
            }
            exit 1
        }
        throw
    }
}
