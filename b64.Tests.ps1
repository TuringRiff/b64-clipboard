#Requires -Version 5.1

<#
.SYNOPSIS
    b64.ps1 的 Pester 测试。
.DESCRIPTION
    运行：.\Invoke-Test.ps1
    或者：Invoke-Pester -Path .\b64.Tests.ps1
#>

BeforeAll {
    $script:Sut = Join-Path $PSScriptRoot 'b64.ps1'

    # 测试会反复改写剪贴板，跑完必须还原，否则会吃掉使用者手上的内容
    $script:OriginalClipboard = Get-Clipboard -Raw

    # 用子进程跑，才能断言退出码和"弹窗被抑制"这类进程级行为
    function Invoke-Sut {
        param([string[]]$Argument, [string]$ClipboardText)

        if ($PSBoundParameters.ContainsKey('ClipboardText')) {
            Set-Clipboard -Value $ClipboardText
        }
        $exe = if ($PSVersionTable.PSEdition -eq 'Core') {
            (Get-Process -Id $PID).Path
        } else {
            'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
        }
        $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:Sut) + $Argument
        $out = & $exe @all 2>&1
        [pscustomobject]@{
            ExitCode  = $LASTEXITCODE
            Output    = ($out | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n"
            Clipboard = Get-Clipboard -Raw
        }
    }

    function ConvertTo-B64 {
        param([byte[]]$Byte)
        [Convert]::ToBase64String($Byte)
    }
}

AfterAll {
    if ([string]::IsNullOrEmpty($script:OriginalClipboard)) {
        # Set-Clipboard 不接受空字符串，只能走 WinForms 清空
        try {
            Add-Type -AssemblyName System.Windows.Forms
            [System.Windows.Forms.Clipboard]::Clear()
        } catch {
            Write-Warning "无法清空剪贴板：$($_.Exception.Message)"
        }
    } else {
        Set-Clipboard -Value $script:OriginalClipboard
    }
}

Describe 'b64.ps1' {

    Context '静态质量' {

        It '文件带 UTF-8 BOM（5.1 下没有 BOM 会直接无法解析）' {
            $bytes = [System.IO.File]::ReadAllBytes($script:Sut)
            $bytes[0] | Should -Be 0xEF
            $bytes[1] | Should -Be 0xBB
            $bytes[2] | Should -Be 0xBF
        }

        It '在当前 PowerShell 下语法无错误' {
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile(
                $script:Sut, [ref]$null, [ref]$errors)
            $errors.Count | Should -Be 0
        }

        It 'PSScriptAnalyzer 无 Error/Warning' -Skip:(-not (Get-Module -ListAvailable PSScriptAnalyzer)) {
            $found = Invoke-ScriptAnalyzer -Path $script:Sut -Severity Error, Warning
            $found | Should -BeNullOrEmpty
        }

        It '提供了 comment-based help' {
            $help = Get-Help $script:Sut
            $help.Synopsis | Should -Not -BeNullOrEmpty
            $help.Description | Should -Not -BeNullOrEmpty
        }
    }

    Context '编码方向' {

        It 'ASCII 文本按 UTF-8 编码' {
            & $script:Sut -Text 'Hello' -Mode Encode | Should -Be 'SGVsbG8='
        }

        It '中文按 UTF-8 编码' {
            & $script:Sut -Text '你好世界' -Mode Encode | Should -Be '5L2g5aW95LiW55WM'
        }

        It '保留末尾换行，不做静默裁剪' {
            & $script:Sut -Text "hello`r`n" -Mode Encode | Should -Be 'aGVsbG8NCg=='
        }

        It '空字符串编码为空 Base64' {
            & $script:Sut -Text '' -Mode Encode | Should -Be ''
        }
    }

    Context '解码方向' {

        It '标准带填充 Base64' {
            & $script:Sut -Text 'SGVsbG8=' -Mode Decode | Should -Be 'Hello'
        }

        It '无填充也能解（自动补 =）' {
            & $script:Sut -Text 'YWJjZA' -Mode Decode | Should -Be 'abcd'
        }

        It '剥离空格与换行' {
            & $script:Sut -Text "SGVs`r`n bG8=" -Mode Decode | Should -Be 'Hello'
        }

        It 'URL-safe 变体（- 和 _）' {
            & $script:Sut -Text 'YWJjP2Q-ZWY_' -Mode Decode | Should -Be 'abc?d>ef?'
        }

        It '剥除 UTF-8 BOM' {
            $b = [System.Text.Encoding]::UTF8.GetPreamble() + [System.Text.Encoding]::UTF8.GetBytes('x')
            & $script:Sut -Text (ConvertTo-B64 $b) -Mode Decode | Should -Be 'x'
        }

        It '中文往返一致' {
            $enc = & $script:Sut -Text '你好，世界！' -Mode Encode
            & $script:Sut -Text $enc -Mode Decode | Should -Be '你好，世界！'
        }
    }

    Context '文本编码识别' {

        It '识别无 BOM 的 UTF-16LE（powershell -EncodedCommand 载荷）' {
            $payload = ConvertTo-B64 ([System.Text.Encoding]::Unicode.GetBytes('Get-Process'))
            & $script:Sut -Text $payload -Mode Decode | Should -Be 'Get-Process'
        }

        It '识别带 BOM 的 UTF-16LE' {
            $b = [System.Text.Encoding]::Unicode.GetPreamble() +
                 [System.Text.Encoding]::Unicode.GetBytes('中文 UTF-16')
            & $script:Sut -Text (ConvertTo-B64 $b) -Mode Decode | Should -Be '中文 UTF-16'
        }

        It '识别带 BOM 的 UTF-16BE' {
            $be = [System.Text.Encoding]::BigEndianUnicode
            $b = $be.GetPreamble() + $be.GetBytes('big endian')
            & $script:Sut -Text (ConvertTo-B64 $b) -Mode Decode | Should -Be 'big endian'
        }

        It '识别无 BOM 的 UTF-16BE' {
            $b = [System.Text.Encoding]::BigEndianUnicode.GetBytes('plain BE text')
            & $script:Sut -Text (ConvertTo-B64 $b) -Mode Decode | Should -Be 'plain BE text'
        }

        It 'Decode 模式下用 FallbackEncoding 兜底非 UTF-8 字节' {
            if ('System.Text.CodePagesEncodingProvider' -as [type]) {
                [System.Text.Encoding]::RegisterProvider([System.Text.CodePagesEncodingProvider]::Instance)
            }
            $gbk = [System.Text.Encoding]::GetEncoding('GB18030')
            $b = $gbk.GetBytes('简体中文')
            & $script:Sut -Text (ConvertTo-B64 $b) -Mode Decode -FallbackEncoding GB18030 |
                Should -Be '简体中文'
        }

        It '全新子进程下 FallbackEncoding 代码页依然可用' {
            $b = [byte[]]@(0xBC, 0xF2, 0xCC, 0xE5, 0xD6, 0xD0, 0xCE, 0xC4) # '简体中文' 的 GB18030 字节
            $r = Invoke-Sut -Argument @('-Text', (ConvertTo-B64 $b), '-Mode', 'Decode', '-FallbackEncoding', 'GB18030')
            $r.ExitCode | Should -Be 0
            $r.Output.Trim() | Should -Be '简体中文'
        }
    }

    Context 'Auto 方向判定' {

        It '真正的 Base64 会被解码：<Label>' -ForEach @(
            @{ InputText = 'SGVsbG8=';         Expected = 'Hello';    Label = '带填充' }
            @{ InputText = '5L2g5aW95LiW55WM'; Expected = '你好世界'; Label = '中文' }
            @{ InputText = 'YWJjZA';           Expected = 'abcd';     Label = '无填充' }
            @{ InputText = 'eyJhIjoxfQ==';     Expected = '{"a":1}';  Label = 'JSON' }
        ) {
            & $script:Sut -Text $InputText | Should -Be $Expected
        }

        It '形似 Base64 但解出乱码的普通文本会被编码：<Label>' -ForEach @(
            @{ InputText = 'test';                          Label = '4 字母单词' }
            @{ InputText = '12345678';                      Label = '纯数字' }
            @{ InputText = 'abcdefghijklmnopqrst';          Label = '20 字母串' }
            @{ InputText = 'ab cd ef gh ij kl mn op qr st'; Label = '去空格后为 4 的倍数' }
            @{ InputText = 'iVBORw0KGgoAAAANSUhEUg==';      Label = 'PNG 二进制载荷' }
            @{ InputText = '这是一段普通中文';               Label = '普通中文' }
        ) {
            $expected = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($InputText))
            & $script:Sut -Text $InputText | Should -Be $expected
        }

        It 'Auto 绝不使用 FallbackEncoding 兜底' {
            # GB18030 能"成功"解码任意字节；若 Auto 兜底，这里会解出乱码而不是编码
            $garbage = 'abcdefghijklmnopqrst'
            $result = & $script:Sut -Text $garbage -FallbackEncoding GB18030
            $result | Should -Be ([Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($garbage)))
        }
    }

    Context '管道与参数' {

        It '支持管道输入' {
            'SGVsbG8=' | & $script:Sut | Should -Be 'Hello'
        }

        It '支持多项管道输入，逐项处理' {
            $r = @('SGVsbG8=', 'd29ybGQ=' | & $script:Sut)
            $r.Count | Should -Be 2
            $r[0] | Should -Be 'Hello'
            $r[1] | Should -Be 'world'
        }

        It '位置参数可用' {
            & $script:Sut 'SGVsbG8=' | Should -Be 'Hello'
        }

        It 'Mode 参数大小写不敏感（兼容旧的 -Mode decode 写法）' {
            & $script:Sut -Text 'SGVsbG8=' -Mode decode | Should -Be 'Hello'
        }

        It '过滤器模式不触碰剪贴板' {
            Set-Clipboard -Value 'SENTINEL'
            & $script:Sut -Text 'SGVsbG8=' | Out-Null
            Get-Clipboard -Raw | Should -Be 'SENTINEL'
        }
    }

    Context '错误处理' {

        It '过滤器模式下非法内容抛异常：<Label>' -ForEach @(
            @{ InputText = 'hi!!!'; Label = '含非 Base64 字符' }
            @{ InputText = 'abcde'; Label = '长度模 4 余 1' }
            @{ InputText = 'ab';    Label = '过短' }
        ) {
            { & $script:Sut -Text $InputText -Mode Decode } | Should -Throw
        }

        It '-OutFile 用在编码方向时报错' {
            $tmp = Join-Path ([System.IO.Path]::GetTempPath()) 'b64_should_not_exist.bin'
            { & $script:Sut -Text 'plain text' -Mode Encode -OutFile $tmp } | Should -Throw
            Test-Path $tmp | Should -BeFalse
        }
    }

    Context '-OutFile 二进制还原' {

        BeforeAll {
            $script:TempOut = Join-Path ([System.IO.Path]::GetTempPath()) "b64_test_$([guid]::NewGuid()).bin"
        }
        AfterAll {
            Remove-Item $script:TempOut -ErrorAction SilentlyContinue
        }

        It '无损还原任意字节（含 NUL 与高位字节）' {
            $original = [byte[]]@(0x00, 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xFF, 0xFE)
            & $script:Sut -Text (ConvertTo-B64 $original) -Mode Decode -OutFile $script:TempOut
            $written = [System.IO.File]::ReadAllBytes($script:TempOut)
            $written | Should -Be $original
        }

        It '-Mode Decode -OutFile 跳过文本转换（即使传入不存在的 FallbackEncoding 也不报错）' {
            $original = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0xFF, 0xFE, 0x80, 0x81)
            & $script:Sut -Text (ConvertTo-B64 $original) -Mode Decode -OutFile $script:TempOut -FallbackEncoding 'NoSuchEncoding_XYZ'
            $written = [System.IO.File]::ReadAllBytes($script:TempOut)
            $written | Should -Be $original
        }

        It 'Auto 模式下解码文本配合 -OutFile 仍能写出原始字节' {
            & $script:Sut -Text 'SGVsbG8=' -OutFile $script:TempOut
            [System.IO.File]::ReadAllBytes($script:TempOut) | Should -Be ([System.Text.Encoding]::ASCII.GetBytes('Hello'))
        }

        It '-WhatIf 不写文件' {
            $probe = Join-Path ([System.IO.Path]::GetTempPath()) "b64_whatif_$([guid]::NewGuid()).bin"
            & $script:Sut -Text 'SGVsbG8=' -Mode Decode -OutFile $probe -WhatIf
            Test-Path $probe | Should -BeFalse
        }
    }

    Context '剪贴板模式（子进程，断言退出码）' {

        It '解码后写回剪贴板并返回 0' {
            $r = Invoke-Sut -Argument @('-Quiet') -ClipboardText 'SGVsbG8='
            $r.ExitCode | Should -Be 0
            $r.Clipboard | Should -Be 'Hello'
        }

        It '编码后写回剪贴板并返回 0' {
            $r = Invoke-Sut -Argument @('-Quiet', '-Mode', 'Encode') -ClipboardText 'Hello'
            $r.ExitCode | Should -Be 0
            $r.Clipboard | Should -Be 'SGVsbG8='
        }

        It '剪贴板为空时返回 1 且不改写剪贴板' {
            $r = Invoke-Sut -Argument @('-Quiet') -ClipboardText '   '
            $r.ExitCode | Should -Be 1
            $r.Clipboard | Should -Be '   '
        }

        It '解码失败时返回 1 且保留原剪贴板' {
            $r = Invoke-Sut -Argument @('-Quiet', '-Mode', 'Decode') -ClipboardText 'hi!!!'
            $r.ExitCode | Should -Be 1
            $r.Clipboard | Should -Be 'hi!!!'
        }

        It '误判防护：普通文本被编码而不是洗成乱码' {
            $r = Invoke-Sut -Argument @('-Quiet') -ClipboardText 'ab cd ef gh ij kl mn op qr st'
            $r.ExitCode | Should -Be 0
            $r.Clipboard | Should -Be 'YWIgY2QgZWYgZ2ggaWoga2wgbW4gb3AgcXIgc3Q='
        }

        It '-PassThru 同时输出到管道' {
            $r = Invoke-Sut -Argument @('-Quiet', '-PassThru') -ClipboardText 'SGVsbG8='
            $r.Output.Trim() | Should -Be 'Hello'
            $r.Clipboard | Should -Be 'Hello'
        }

        It '-WhatIf 不改写剪贴板' {
            $r = Invoke-Sut -Argument @('-Quiet', '-WhatIf') -ClipboardText 'SGVsbG8='
            $r.Clipboard | Should -Be 'SGVsbG8='
        }
    }
}
