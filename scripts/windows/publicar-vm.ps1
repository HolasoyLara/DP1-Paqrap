# PaqRap - publica la version compilada en una VM Linux por SSH.
# Copia el .jar (por defecto dist\paqrap-app.jar) y scripts\linux\desplegar-vm.sh a la VM y ejecuta
# la instalacion (o actualizacion) del servicio. Usa el cliente OpenSSH que ya trae Windows 10/11.
# Uso: PUBLICAR-VM.bat usuario@servidor [-Puerto 8080] [-Nginx] [-Jar ruta\paqrap-app.jar] [-Compilar]
#  o:  powershell -ExecutionPolicy Bypass -File scripts\windows\publicar-vm.ps1 -Servidor usuario@servidor
#  -Nginx: la app queda en 127.0.0.1:Puerto y nginx la publica en el puerto 80 (VMs con solo el 80 abierto).
param(
    [Parameter(Mandatory = $true)][string]$Servidor,
    [int]$Puerto = 8080,
    [switch]$Nginx,
    # no se llama $Jar porque comun.ps1 usa $script:Jar (la ruta de dist\paqrap-app.jar) y la pisaria
    [Alias('Jar')][string]$RutaJar = '',
    [switch]$Compilar
)

. (Join-Path $PSScriptRoot 'comun.ps1')

try {
    foreach ($exe in 'ssh.exe', 'scp.exe') {
        if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) {
            throw "No se encontro $exe. Active el 'Cliente OpenSSH' en Configuracion > Aplicaciones > Caracteristicas opcionales."
        }
    }
    if ($RutaJar) {
        if (-not (Test-Path -LiteralPath $RutaJar)) { throw "No existe el archivo $RutaJar" }
        $archivoJar = (Resolve-Path -LiteralPath $RutaJar).Path
    } else {
        if ($Compilar -or -not (Test-Path -LiteralPath $script:Jar)) {
            & (Join-Path $PSScriptRoot 'compilar.ps1')
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $script:Jar)) { throw 'La compilacion no genero dist\paqrap-app.jar.' }
        }
        $archivoJar = $script:Jar
    }
    $instalador = Join-Path $script:Raiz 'scripts\linux\desplegar-vm.sh'
    $mb = [math]::Round((Get-Item -LiteralPath $archivoJar).Length / 1MB, 1)
    $opciones = if ($Nginx) { ' --nginx' } else { '' }

    $nombreJar = Split-Path -Leaf $archivoJar
    if ($nombreJar -match '\s') { throw "El nombre del .jar no debe tener espacios: $nombreJar" }

    Escribir-Paso "Copiando $nombreJar ($mb MB) y desplegar-vm.sh a ${Servidor}:/tmp (pedira la contrasena SSH)..."
    & scp.exe $archivoJar $instalador "${Servidor}:/tmp/"
    if ($LASTEXITCODE -ne 0) { throw 'No se pudo copiar a la VM (revise el usuario, la direccion y el acceso SSH).' }

    Escribir-Paso 'Instalando o actualizando el servicio en la VM (pedira otra vez la contrasena SSH y luego la de sudo)...'
    & ssh.exe -t $Servidor "sed -i 's/\r$//' /tmp/desplegar-vm.sh && sudo bash /tmp/desplegar-vm.sh /tmp/$nombreJar $Puerto$opciones"
    if ($LASTEXITCODE -ne 0) { throw 'La instalacion en la VM no termino bien. Revise los mensajes anteriores.' }
    Escribir-Ok 'Publicacion terminada.'
    exit 0
} catch {
    Escribir-Error "No se pudo publicar PaqRap: $($_.Exception.Message)"
    exit 1
}
