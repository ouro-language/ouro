# Shared live and replay checks. Reconstruct the cache keys and
# canonical files from the independently authenticated source manifest.
function Get-CacheHash([string] $Text) {
    $raw = [Text.Encoding]::UTF8.GetBytes($Text)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($raw)).ToLowerInvariant()
}

function Get-KeyHash($Fields) {
    return Get-CacheHash (ConvertTo-Json -InputObject $Fields -Depth 20 -Compress -EscapeHandling EscapeNonAscii)
}

function Get-ReportBytes($Fields) {
    $text = ConvertTo-Json -InputObject $Fields -Depth 20 -EscapeHandling EscapeNonAscii
    return $text.Replace("`r`n","`n") + "`n"
}

function Get-ToolKey {
    $identity = [ordered]@{
        bytes = (Get-Item -LiteralPath $scriptFile).Length
        path = $scriptFile
        sha256 = (Get-FileHash -LiteralPath $scriptFile).Hash.ToLowerInvariant()
    }
    return Get-KeyHash ([ordered]@{kind='ouro.selfhost-module-cache-tool.v1'; schema='v1'; tools=@{$scriptFile=$identity}})
}

function Confirm-CacheArtifact([string] $Part, [string] $Key, $Body) {
    $path = "$bank/$Part/build_anvil_module_cache__$Key.json"
    $artifact = [ordered]@{artifact_sha256 = Get-CacheHash (Get-ReportBytes $Body)}
    foreach ($field in $Body.Keys) { $artifact[$field] = $Body[$field] }
    Lock-ClientFile $locks $path
    Confirm-Bytes $path (Get-ReportBytes $artifact)
}

# Fields are in ordinal key order for both hash_json and pretty-printed artifacts.
function Get-CacheRows([string] $Label, [string] $LeafText) {
    $entries = @()
    $edges = @()
    foreach ($index in 0,1) {
        $leaf = $index -eq 0
        $file = $manifest.files[$index]
        $path = "$caseRoot/$($file[0])"
        $text = if ($leaf) { $LeafText } else { $file[1] }
        $source = [ordered]@{bytes=[Text.Encoding]::UTF8.GetByteCount($text); path=$path; sha256=Get-CacheHash $text}
        $imports = @()
        if (!$leaf) { $imports = @("$caseRoot/leaf.ouro") }
        $decls = @([regex]::Matches($text, '(?m)^\s*(def|inductive|record|axiom|theorem|lemma|effect|handler)\s+([A-Za-z_][A-Za-z0-9_'']*)') |
            ForEach-Object { $_.Groups[1].Value + ':' + $_.Groups[2].Value })
        $direct = Get-KeyHash ([ordered]@{decls=$decls; imports=$imports; kind='ouro.selfhost-module.direct.v1'
            path=$path; source=$source; tool_hash=$toolKey})
        $edges += [ordered]@{direct_key=$direct; path=$path}
        $entries += [ordered]@{direct_key=$direct; path=$path; source=$source}
        $closure = Get-KeyHash ([ordered]@{closure=$edges; fuel='16000'; kind='ouro.selfhost-module.closure.v1'
            path=$path; seed=$null; tool_hash=$toolKey})
        $phases = [ordered]@{}
        foreach ($phase in 'elab','extract','import','lower','parse') {
            if ($phase -in 'import','parse') { $body = [ordered]@{direct_key=$direct; path=$path; phase=$phase} }
            else { $body = [ordered]@{closure_key=$closure; path=$path; phase=$phase} }
            $phases[$phase] = Get-KeyHash $body
        }
        Confirm-CacheArtifact direct $direct ([ordered]@{decls=$decls; direct_key=$direct; imports=$imports
            kind='ouro.selfhost-module-direct-artifact.v1'; path=$path; source=$source; tool_hash=$toolKey})
        Confirm-CacheArtifact closure $closure ([ordered]@{closure=$entries; closure_key=$closure; fuel='16000'
            kind='ouro.selfhost-module-closure-artifact.v1'; path=$path; phase_keys=$phases; root=$path; seed=$null; tool_hash=$toolKey})
        $mode = switch ($Label) { 'warm' { 'hit' } 'disabled' { 'disabled' } default { 'miss' } }
        $directMode = if (!$leaf -and $Label -eq 'changed') { 'hit' } else { $mode }
        [ordered]@{bytes=$source.bytes; closure_cache=$mode; closure_key=$closure; decl_count=$decls.Count
            direct_cache=$directMode; direct_key=$direct; imports=$imports; path=$path; phase_keys=$phases; source_sha256=$source.sha256}
    }
}

function Confirm-CacheDocument([string] $Label, [string] $LeafText, [string] $Report,
    [int] $DirectHits, [int] $ClosureHits) {
    $rows = @(Get-CacheRows $Label $LeafText)
    $summary = [ordered]@{closure_hits=$ClosureHits; closure_misses=2-$ClosureHits; direct_hits=$DirectHits
        direct_misses=2-$DirectHits; modules=2}
    $document = [ordered]@{cache_enabled=($Label -ne 'disabled'); fuel='16000'; kind='ouro.anvil-module-cache.v1'
        modules=$rows; summary=$summary; tool_hash=$toolKey}
    Lock-ClientFile $locks $Report
    Confirm-Bytes $Report (Get-ReportBytes $document)
}
