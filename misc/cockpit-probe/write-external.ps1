param([Parameter(Mandatory=$true)][string]$Path)
Add-Content -LiteralPath $Path -Value 'external-change' -Encoding utf8
