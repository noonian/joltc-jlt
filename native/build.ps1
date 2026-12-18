# Build joltc and the joltc shim into native/lib on Windows: build.sh's
# twin, until jolt has one way to run a build on every platform. Keep the
# pin and the options in step with build.sh. Needs git, CMake, Ninja and
# LLVM's clang, which targets MSVC and links against Visual Studio's
# Build Tools. Ninja because CMake otherwise picks the Visual Studio
# generator, which ignores CMAKE_BUILD_TYPE and the compiler it is given.
# CC and CXX pick other compilers. Windows PowerShell 5.1, which every
# Windows has:
#   powershell -NoProfile -ExecutionPolicy Bypass -File native/build.ps1
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

# A native command's failure does not stop the script, whatever
# $ErrorActionPreference says, so each one is checked.
function Invoke-Checked {
  & $args[0] @($args | Select-Object -Skip 1)
  if ($LASTEXITCODE -ne 0) { throw "$($args[0]) exited with $LASTEXITCODE" }
}

$JoltcRepo = if ($env:JOLTC_REPO) { $env:JOLTC_REPO } else { 'https://github.com/amerkoleci/joltc.git' }
$JoltcSha  = if ($env:JOLTC_SHA)  { $env:JOLTC_SHA }  else { '886e088675bae3a086f8318c7803f8ee962c2f2c' }   # as build.sh

if (-not (Test-Path joltc/.git)) {
  Write-Output "fetching joltc $JoltcSha"
  Invoke-Checked git init -q joltc
  Push-Location joltc
  try {
    Invoke-Checked git remote add origin $JoltcRepo
    Invoke-Checked git fetch -q --depth 1 origin $JoltcSha
    Invoke-Checked git checkout -q FETCH_HEAD
  } finally { Pop-Location }
}

$cc  = if ($env:CC)  { $env:CC }  else { 'clang' }
$cxx = if ($env:CXX) { $env:CXX } else { 'clang++' }
$cxxPath = (Get-Command $cxx).Source -replace '\\', '/'

# A build directory configured somewhere else, with another generator or
# with another compiler cannot be reused; start it over rather than let
# cmake refuse it
$cache = 'joltc/build/CMakeCache.txt'
if (Test-Path $cache) {
  $text = Get-Content -Raw $cache
  $here = ((Resolve-Path joltc).Path -replace '\\', '/')
  if (-not $text.Contains("CMAKE_HOME_DIRECTORY:INTERNAL=$here`n") -and
      -not $text.Contains("CMAKE_HOME_DIRECTORY:INTERNAL=$here`r`n")) {
    Write-Output 'the build directory was configured elsewhere; starting it over'
    Remove-Item -Recurse -Force joltc/build
  } elseif ($text -notmatch 'CMAKE_GENERATOR:INTERNAL=Ninja\r?\n') {
    Write-Output 'the build directory was configured with another generator; starting it over'
    Remove-Item -Recurse -Force joltc/build
  } elseif (-not $text.Contains("=$cxxPath")) {
    Write-Output 'the build directory was configured with another compiler; starting it over'
    Remove-Item -Recurse -Force joltc/build
  }
}

# ENABLE_SANITIZER makes joltc's temp allocator malloc, as build.sh explains
Invoke-Checked cmake -S joltc -B joltc/build -G Ninja -DCMAKE_BUILD_TYPE=Release `
  "-DCMAKE_C_COMPILER=$cc" "-DCMAKE_CXX_COMPILER=$cxxPath" `
  "-DCMAKE_CXX_FLAGS=$env:CXXFLAGS -DENABLE_SANITIZER" `
  -DJPH_BUILD_SHARED=ON -DJPH_SAMPLES=OFF -DJPH_TESTS=OFF `
  -DUSE_ASSERTS=OFF -DGENERATE_DEBUG_SYMBOLS=OFF | Out-Null
Invoke-Checked cmake --build joltc/build

New-Item -ItemType Directory -Force lib | Out-Null

# A DLL a process has loaded (`jolt native` itself, since deps.edn
# declares them) cannot be overwritten, but it can be renamed: the old one
# moves aside and the new one takes its name.
function Install-Fresh($from, $to) {
  if (Test-Path $to) {
    Remove-Item -ErrorAction SilentlyContinue "$to.old"
    Move-Item -Force $to "$to.old"
  }
  Copy-Item $from $to
  Remove-Item -ErrorAction SilentlyContinue "$to.old"
}

# joltc.dll beside the shim, and its import library to link the shim with
Install-Fresh joltc/build/bin/joltc.dll lib/joltc.dll
Copy-Item -Force joltc/build/lib/joltc.lib lib/joltc.lib

# No -fPIC, which clang refuses for MSVC, no rpath (Windows finds a DLL's
# dependencies beside it, or already loaded by name) and no -lpthread
# (the shim locks with Windows' own SRWLOCK). The shim's import library
# and export file are not needed.
Invoke-Checked $cc -O2 -shared -I joltc/include -o lib/joltc_shim.dll.new joltc_shim.c -L lib -ljoltc
Install-Fresh lib/joltc_shim.dll.new lib/joltc_shim.dll
Remove-Item -ErrorAction SilentlyContinue lib/joltc_shim.dll.new, lib/joltc_shim.lib, lib/joltc_shim.exp, lib/joltc_shim.dll.lib, lib/joltc_shim.dll.exp
Write-Output 'built lib/joltc.dll and lib/joltc_shim.dll'
