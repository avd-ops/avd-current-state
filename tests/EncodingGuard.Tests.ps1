#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Guards against invalid UTF-8 and double-encoded UTF-8 mojibake across text files in the repository.

BeforeAll {
    $script:root = Split-Path $PSScriptRoot -Parent
    $script:utf8Strict = [System.Text.UTF8Encoding]::new($false, $true)
    $script:extensions = @('.md', '.ps1', '.psm1', '.json', '.js', '.mjs', '.html', '.css', '.yml', '.yaml')

    # Construct markers from code points so this guard file never matches itself.
    # Windows-1252 double-encoded UTF-8 sequences (e.g., E2 80 94 -> 00E2 20AC 201D).
    $script:mojibakeMarkers = @(
        @{ Name = 'em-dash mojibake';            Value = (-join [char[]]@(0x00E2, 0x20AC, 0x201D)) }
        @{ Name = 'en-dash mojibake';            Value = (-join [char[]]@(0x00E2, 0x20AC, 0x201C)) }
        @{ Name = 'right single quote mojibake'; Value = (-join [char[]]@(0x00E2, 0x20AC, 0x2122)) }
        @{ Name = 'left double quote mojibake';  Value = (-join [char[]]@(0x00E2, 0x20AC, 0x0153)) }
        @{ Name = 'bullet mojibake';             Value = (-join [char[]]@(0x00E2, 0x20AC, 0x00A2)) }
        @{ Name = 'ellipsis mojibake';           Value = (-join [char[]]@(0x00E2, 0x20AC, 0x00A6)) }
        @{ Name = 'middle-dot mojibake';         Value = (-join [char[]]@(0x00C2, 0x00B7)) }
        @{ Name = 'NBSP mojibake';               Value = (-join [char[]]@(0x00C2, 0x00A0)) }
    )

    $script:repoTextFiles = @(
        Get-ChildItem -Path $script:root -Recurse -File | Where-Object {
            $rel = $_.FullName.Substring($script:root.Length).TrimStart('\', '/')
            if ($rel -match '(^|[\\/])(\.git|node_modules)([\\/]|$)') { return $false }
            return $script:extensions -contains $_.Extension.ToLowerInvariant()
        }
    )
}

Describe 'Repository UTF-8 and mojibake guard' {
    It 'scans repository text files' {
        $script:repoTextFiles.Count | Should -BeGreaterThan 0
    }

    It 'contains only valid UTF-8 with zero mojibake markers' {
        $findings = [System.Collections.Generic.List[string]]::new()

        foreach ($file in $script:repoTextFiles) {
            $rel = $file.FullName.Substring($script:root.Length).TrimStart('\', '/')
            try {
                $content = [System.IO.File]::ReadAllText($file.FullName, $script:utf8Strict)
            } catch {
                $findings.Add("${rel}: invalid UTF-8 ($($_.Exception.Message))")
                continue
            }

            $lines = $content -split "`r?`n"
            for ($i = 0; $i -lt $lines.Count; $i++) {
                $line = $lines[$i]
                foreach ($marker in $script:mojibakeMarkers) {
                    if ($line.Contains($marker.Value)) {
                        $findings.Add("${rel}:$($i + 1): $($marker.Name)")
                    }
                }
            }
        }

        $findings | Should -BeNullOrEmpty -Because ($findings -join [Environment]::NewLine)
    }
}
