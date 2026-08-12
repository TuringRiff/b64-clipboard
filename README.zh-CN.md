# b64-clipboard

Windows 剪贴板 Base64 编解码。复制内容，敲启动器关键字，粘贴结果。

[English](README.md)

方向自动判断。和粗糙的实现不同，它不会毁掉你的剪贴板——只是"形似 Base64"的普通文本会被编码，而不是解成乱码。

## 环境

Windows PowerShell 5.1 或 PowerShell 7，无依赖，把 `b64.ps1` 放哪都行。

## 用法

```powershell
# 剪贴板模式：读剪贴板 -> 处理 -> 写回 -> 弹窗
.\b64.ps1                     # 自动判断方向
.\b64.ps1 -Mode Decode        # 强制解码
.\b64.ps1 -Quiet              # 不弹窗

# 过滤器模式：给了输入就走管道，完全不碰剪贴板
'SGVsbG8=' | .\b64.ps1                    # -> Hello
.\b64.ps1 -Text 'hi' -Mode Encode         # -> aGk=

# 无损还原二进制
.\b64.ps1 -Text $b64 -Mode Decode -OutFile image.png
```

| 参数 | 说明 |
| --- | --- |
| `-Text` | 输入文本，支持管道和位置参数。省略则读剪贴板 |
| `-Mode` | `Auto`（默认）/ `Decode` / `Encode`，大小写不敏感 |
| `-OutFile` | 把解码结果按原始字节写文件，二进制安全 |
| `-FallbackEncoding` | 严格 UTF-8 失败时的兜底编码，默认 `GB18030`。**仅 `-Mode Decode` 生效** |
| `-PassThru` | 剪贴板模式下，结果同时输出到管道 |
| `-Quiet` | 不弹窗，并且完全不加载 WinForms |

`-WhatIf`、`-Verbose` 等通用参数都可用，`-Verbose` 会打印 Auto 的判定依据。退出码成功 `0`、失败 `1`。完整帮助：`Get-Help .\b64.ps1 -Full`。

## 启动器配置（Listary 等）

Target 填 `powershell.exe`，或者用 `pwsh.exe`，启动快一倍左右。Arguments：

```
-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\path\to\b64.ps1"
```

建议配三个关键字：`b64`（自动）、`b64d`（追加 `-Mode Decode`）、`b64e`（追加 `-Mode Encode`）。

## Auto 怎么判断方向

只有当输入是合法 Base64 **且**解码结果确实是文本时才解码——不含控制字符，且能按严格 UTF-8 或识别出的 BOM / UTF-16 解出来。其余一律编码。

所以 `test`、`12345678`、`abcdefghijklmnopqrst` 都会被编码：它们形式上都是合法 Base64，但解出来是乱码。

Auto 模式刻意从不使用 `-FallbackEncoding`。GB18030 这类编码对任意字节序列都能"解码成功"，兜底会让上面的文本校验形同虚设。

解码时识别 UTF-8/16/32 的 BOM，无 BOM 时按空字节分布探测 UTF-16，因此 `powershell -EncodedCommand` 的载荷可以直接解开：

```powershell
PS> .\b64.ps1 -Text 'RwBlAHQALQBQAHIAbwBjAGUAcwBzAA==' -Mode Decode
Get-Process
```

## b64.ps1 必须保持 UTF-8 with BOM

没有 BOM 时，Windows PowerShell 5.1 会按 ANSI 读这个文件。CP1252 下脚本里非 ASCII 字符的 UTF-8 字节会变成弯引号，而 PowerShell 把它们当作合法的字符串定界符——后果是脚本直接无法解析，而不只是显示乱码。另存为时选 "UTF-8 with BOM"，`.\Invoke-Test.ps1` 里有用例专门盯这件事。

## 说明

- 极短的串（4 字节左右）可能有歧义，用 `b64d` / `b64e` 明确指定。
- 无 BOM 的 UTF-16 探测依赖内容里有 ASCII 字符；纯非 ASCII 且无 BOM 的 UTF-16 会落到兜底编码。
- 编码方向完整保留输入，包括末尾换行。
- 剪贴板里是图片或文件而非文本时，脚本会提示并退出，不做任何改动。

## 测试

```powershell
.\Invoke-Test.ps1                      # 两个 PowerShell 都跑
Invoke-Pester -Path .\b64.Tests.ps1    # 只跑当前 host
```

48 个用例，覆盖编解码往返、Auto 的正反判定、BOM 处理、管道、退出码、二进制还原和 `-WhatIf`。需要 Pester 5+。跑完会还原你的剪贴板。

## 许可

[MIT](LICENSE)
