# The runner's CPU: model, cores and the vector features .NET sees (runner CPUs differ between jobs).
$c = Get-CimInstance Win32_Processor | Select-Object -First 1
"HOST cpu: $($c.Name.Trim()) cores=$($c.NumberOfCores) threads=$($c.NumberOfLogicalProcessors)"
"HOST features: avx=$([System.Runtime.Intrinsics.X86.Avx]::IsSupported) avx2=$([System.Runtime.Intrinsics.X86.Avx2]::IsSupported) avx512f=$([System.Runtime.Intrinsics.X86.Avx512F]::IsSupported) fma=$([System.Runtime.Intrinsics.X86.Fma]::IsSupported)"
"HOST memory: $([math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)) GB"
"HOST os: $([Environment]::OSVersion.VersionString)"
