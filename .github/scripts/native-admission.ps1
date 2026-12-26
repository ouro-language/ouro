param(
  [string] $Observer = '_build/bin/coil.exe',
  [string] $Out = '_build/results/admission'
)
$ErrorActionPreference = 'Stop'
$env:PATH = ''
$null = New-Item -ItemType Directory -Path $Out
$source = 'a' * 40
$manifest = 'b' * 64
$full = [ordered]@{
  kind='ouro.release-candidate-observation.v1'; source_sha=$source
  env=[ordered]@{
    GITHUB_EVENT_NAME='push'; RELEASE_SNAPSHOT='false'; GITHUB_REPOSITORY='ouro-language/ouro'
    GITHUB_REF='refs/tags/v1'; GITHUB_SHA=$source
  }
  full=[ordered]@{result='success'; tested_sha=$source; manifest_sha256=$manifest; complete='true'}
}
$ci = [ordered]@{
  kind=$full.kind; source_sha=$source
  env=[ordered]@{
    GITHUB_EVENT_NAME='schedule'; RELEASE_SNAPSHOT='true'; GITHUB_REPOSITORY='ouro-language/ouro'
    GITHUB_REF='refs/heads/main'; GITHUB_SHA=$source
  }
  full=[ordered]@{result='skipped'; tested_sha=''; manifest_sha256=''; complete=''}
  workflow_listing=[ordered]@{
    total_count=1; workflow_runs=@([ordered]@{
      id=9; run_attempt=2; head_sha=$source; event='push'; head_branch='main'
      path='.github/workflows/ouro-pr.yml'; repository=@{full_name='ouro-language/ouro'}
      head_repository=@{full_name='ouro-language/ouro'}; status='completed'; conclusion='success'
    })
  }
  jobs_pages=@([ordered]@{
    total_count=1; jobs=@([ordered]@{
      name='Kernel'; id=12; run_id=9; run_attempt=2; head_sha=$source
      status='completed'; conclusion='success'
      steps=@([ordered]@{name='Require every selected validation job';status='completed';conclusion='success'})
    })
  })
}
function Test-CandidateObservation([string] $Name, $InputDoc, [string] $Expected, [string] $Override='') {
  $path = "$Out/$Name.json"
  [IO.File]::WriteAllText($path, ($InputDoc | ConvertTo-Json -Compress -Depth 20))
  $digest = (Get-FileHash $path).Hash.ToLowerInvariant()
  if ($Override) { $digest = $Override }
  & $Observer toolchain admission verify-candidate --source-sha $source --observation $path --sha256 $digest 1> "$path.out" 2> "$path.err"
  $status = $LASTEXITCODE
  $actual = [IO.File]::ReadAllText("$path.out")
  $errorText = [IO.File]::ReadAllText("$path.err")
  if ($Expected) {
    if ($status -ne 0 -or $errorText.Length -or $actual -cne "$Expected`n") { throw "Wrong candidate result for $Name" }
  } elseif ($status -ne 1 -or $actual.Length -or $errorText -cnotmatch '^RELEASE_ADMISSION: FAIL ') {
    throw "Candidate refusal failed for $Name"
  }
}
$expectedFull = '{"profile":"full","tested_sha":"' + $source + '","manifest_sha256":"' + $manifest + '"}'
$expectedCi = '{"profile":"ci","tested_sha":"' + $source + '","workflow":".github/workflows/ouro-pr.yml","run_id":9,"run_attempt":2,"kernel_job_id":12}'
Test-CandidateObservation full $full $expectedFull
Test-CandidateObservation badhash $full '' ('f' * 64)
$full.full.complete='false'
Test-CandidateObservation incomplete $full ''
Test-CandidateObservation snapshot $ci $expectedCi
$ci.env.GITHUB_REPOSITORY='eluvane/ouro'
Test-CandidateObservation oldname $ci ''
$ci.env.GITHUB_REPOSITORY='ouro-language/ouro'
$observedRun = $ci.workflow_listing.workflow_runs[0]
$observedRun.repository.full_name='fork/ouro'
Test-CandidateObservation otherrepo $ci ''
$observedRun.repository.full_name='ouro-language/ouro'
$observedRun.head_repository.full_name='eluvane/ouro'
Test-CandidateObservation oldhead $ci ''
$observedRun.head_repository.full_name='ouro-language/ouro'
$ci.env.GITHUB_EVENT_NAME='workflow_dispatch'
Test-CandidateObservation manual $ci $expectedCi
$ci.jobs_pages[0].jobs[0].run_attempt=1
Test-CandidateObservation stale $ci ''
$ci.jobs_pages[0].jobs[0].run_attempt=2
$ci.jobs_pages[0].jobs[0].steps[0].conclusion='failure'
Test-CandidateObservation failed $ci ''
$ci.jobs_pages[0].jobs[0].steps[0].conclusion='success'
$ci.jobs_pages[0].total_count=2
Test-CandidateObservation missing $ci ''
Write-Host "Candidate replay controls passed"
exit 0
