# Fedora (gvisor-windows ADR 0076): its packages are built with -mtls-dialect=gnu2, so their TLS goes through TLS
# descriptors; the %fs census (fs-census.yml) runs it with the switch on. Info only.
$img = 'registry.fedoraproject.org/fedora:latest'
if (Pull $img) {
  try {
    $o = Run-Sh $img "$WorkloadDir/app.sh"
    $line = ($o -split "`n" | Where-Object { $_ -match '^FEDORA ' } | Select-Object -First 1)
    Result 'fedora-tools' ($line -match 'py ok threads=4 sum=1999000 ssl=OpenSSL' -and $line -match 'sort=123') "$(if ($line) { $line.Trim() } else { ($o.Trim() -split "`n" | Select-Object -Last 3) -join ' / ' })"
  } finally {
    Remove-Images @($img)
  }
}
