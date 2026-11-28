#!/usr/bin/env bash
# PaqRap - instala o actualiza el sistema en una VM Linux como servicio systemd.
#
# Uso (en la VM, con el .jar ya copiado):
#   sudo bash desplegar-vm.sh paqrap-app.jar [puerto] [--nginx]
#
# Primera vez: instala Java 21 si falta, crea el usuario de servicio "paqrap", las carpetas
# /opt/paqrap (programa), /var/lib/paqrap (base de datos H2) y /var/log/paqrap (bitacora),
# el archivo de configuracion /etc/paqrap/paqrap.env y el servicio paqrap.service.
# Siguientes veces: reemplaza el .jar (guarda el anterior como paqrap-app.jar.anterior)
# y reinicia el servicio. La base de datos y la configuracion se conservan.
#
# --nginx: la aplicacion escucha solo en 127.0.0.1:puerto y nginx la publica en el puerto 80
# (para VMs donde solo el 80 esta abierto). Los sitios de nginx que ocupaban el puerto 80 se
# desactivan (sus archivos no se borran) y se indica como volver atras.
set -euo pipefail

JAR_ORIGEN=""
PUERTO=""
CON_NGINX=0
for arg in "$@"; do
  case "$arg" in
    --nginx) CON_NGINX=1 ;;
    *) if [ -z "$JAR_ORIGEN" ]; then JAR_ORIGEN="$arg"; else PUERTO="$arg"; fi ;;
  esac
done
PUERTO="${PUERTO:-8080}"
DIR_APP=/opt/paqrap
DIR_DATOS=/var/lib/paqrap
DIR_LOGS=/var/log/paqrap
DIR_CONF=/etc/paqrap
SERVICIO=paqrap
USO="Uso: sudo bash $0 paqrap-app.jar [puerto] [--nginx]"

info() { printf '\033[36m==> %s\033[0m\n' "$*"; }
ok() { printf '\033[32m%s\033[0m\n' "$*"; }
aviso() { printf '\033[33m%s\033[0m\n' "$*"; }
error() { printf '\033[31m%s\033[0m\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || error "Ejecute con sudo. $USO"
[ -n "$JAR_ORIGEN" ] && [ -f "$JAR_ORIGEN" ] || error "No se encontro el archivo .jar. $USO"
[[ "$PUERTO" =~ ^[0-9]+$ ]] || error "Puerto invalido: $PUERTO"
if [ "$CON_NGINX" -eq 1 ]; then
  command -v nginx >/dev/null 2>&1 || error "Se pidio --nginx pero nginx no esta instalado."
  [ "$PUERTO" != "80" ] || error "Con --nginx la aplicacion necesita un puerto interno distinto de 80 (por ejemplo 8081)."
fi

version_java() {
  local v=0
  if command -v java >/dev/null 2>&1; then
    v="$(java -version 2>&1 | sed -nE 's/.*version "([0-9]+).*/\1/p' | head -1)"
  fi
  echo "${v:-0}"
}

# 1) Java 21 o superior
if [ "$(version_java)" -lt 21 ]; then
  info "Instalando Java 21..."
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq
    apt-get install -y -qq openjdk-21-jre-headless curl
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q java-21-openjdk-headless curl
  elif command -v yum >/dev/null 2>&1; then
    yum install -y -q java-21-openjdk-headless curl
  else
    error "No se reconoce el gestor de paquetes. Instale Java 21 manualmente y vuelva a ejecutar."
  fi
fi
JAVA_BIN="$(readlink -f "$(command -v java)")"
info "Java: $JAVA_BIN ($(version_java))"
command -v curl >/dev/null 2>&1 || error "Falta curl (se usa para comprobar que el servicio responde)."

# 2) Usuario y carpetas
id "$SERVICIO" >/dev/null 2>&1 || useradd --system --home-dir "$DIR_APP" --shell /usr/sbin/nologin "$SERVICIO"
mkdir -p "$DIR_APP" "$DIR_DATOS" "$DIR_DATOS/datos-externos" "$DIR_LOGS" "$DIR_CONF"
chown -R "$SERVICIO:$SERVICIO" "$DIR_APP" "$DIR_DATOS" "$DIR_LOGS"

# 3) Configuracion (solo se crea la primera vez, para no pisar cambios manuales)
if [ ! -f "$DIR_CONF/paqrap.env" ]; then
  # el puerto no debe estar ocupado por otro programa (por ejemplo, Tomcat en el 8080)
  if ss -ltnH "sport = :$PUERTO" 2>/dev/null | grep -q .; then
    error "El puerto $PUERTO ya esta en uso por otro programa. Indique otro, por ejemplo: sudo bash $0 $JAR_ORIGEN 8081"
  fi
  info "Creando $DIR_CONF/paqrap.env"
  DIRECCION=""
  [ "$CON_NGINX" -eq 1 ] && DIRECCION="SERVER_ADDRESS=127.0.0.1"
  cat > "$DIR_CONF/paqrap.env" <<EOF
# Configuracion de PaqRap. Despues de editar: sudo systemctl restart $SERVICIO
PORT=$PUERTO
$DIRECCION
PAQRAP_DATOS_DIR=$DIR_DATOS
PAQRAP_DATOS_EXTERNOS=$DIR_DATOS/datos-externos
LOGGING_FILE_NAME=$DIR_LOGS/paqrap.log
TZ=America/Lima
JAVA_OPTS=-Xmx1g -XX:+UseSerialGC -Dfile.encoding=UTF-8 -Duser.timezone=America/Lima
# Origenes permitidos para llamar a la API desde otro dominio (* = todos)
PAQRAP_CORS_ORIGENES=*
EOF
else
  info "Se conserva la configuracion existente ($DIR_CONF/paqrap.env)"
  PUERTO="$(sed -nE 's/^PORT=([0-9]+).*/\1/p' "$DIR_CONF/paqrap.env" | head -1)"
  PUERTO="${PUERTO:-8080}"
fi

# 4) Programa (se guarda la version anterior)
if [ -f "$DIR_APP/paqrap-app.jar" ]; then
  info "Guardando la version anterior en $DIR_APP/paqrap-app.jar.anterior"
  cp -f "$DIR_APP/paqrap-app.jar" "$DIR_APP/paqrap-app.jar.anterior"
fi
install -m 0644 -o "$SERVICIO" -g "$SERVICIO" "$JAR_ORIGEN" "$DIR_APP/paqrap-app.jar"

# 5) Servicio systemd
cat > "/etc/systemd/system/$SERVICIO.service" <<EOF
[Unit]
Description=PaqRap - planificacion y visualizacion de entregas
After=network-online.target
Wants=network-online.target

[Service]
User=$SERVICIO
Group=$SERVICIO
WorkingDirectory=$DIR_APP
EnvironmentFile=$DIR_CONF/paqrap.env
ExecStart=/bin/sh -c 'exec $JAVA_BIN \$JAVA_OPTS -jar $DIR_APP/paqrap-app.jar'
SuccessExitStatus=143
Restart=on-failure
RestartSec=5
TimeoutStopSec=30

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable "$SERVICIO" >/dev/null 2>&1
info "Reiniciando el servicio $SERVICIO..."
systemctl restart "$SERVICIO"

# 6) Firewall (solo si ufw o firewalld estan activos): con nginx se abre el 80, si no el puerto de la app
PUERTO_PUBLICO="$PUERTO"
[ "$CON_NGINX" -eq 1 ] && PUERTO_PUBLICO=80
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
  ufw allow "$PUERTO_PUBLICO/tcp" >/dev/null
elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port="$PUERTO_PUBLICO/tcp" >/dev/null && firewall-cmd --reload >/dev/null
fi

# 7) Espera a que responda /api/salud (hasta 3 minutos)
info "Esperando a que PaqRap responda en el puerto $PUERTO..."
LISTO=0
for _ in $(seq 1 90); do
  if curl -fsS "http://127.0.0.1:$PUERTO/api/salud" >/dev/null 2>&1; then
    LISTO=1
    break
  fi
  if ! systemctl is-active --quiet "$SERVICIO"; then
    journalctl -u "$SERVICIO" -n 30 --no-pager || true
    error "El servicio se detuvo al iniciar. Revise los mensajes anteriores."
  fi
  sleep 2
done
if [ "$LISTO" -ne 1 ]; then
  journalctl -u "$SERVICIO" -n 30 --no-pager || true
  error "PaqRap no respondio a tiempo. Revise: sudo journalctl -u $SERVICIO -n 100"
fi
ok "PaqRap responde en 127.0.0.1:$PUERTO"

# 8) nginx: publica la aplicacion en el puerto 80 (solo despues de comprobar que responde)
if [ "$CON_NGINX" -eq 1 ]; then
  info "Configurando nginx para publicar PaqRap en el puerto 80..."
  cat > /etc/nginx/sites-available/paqrap <<EOF
# PaqRap: publica la aplicacion (127.0.0.1:$PUERTO) en el puerto 80. Generado por desplegar-vm.sh.
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    client_max_body_size 25m;

    location / {
        proxy_pass http://127.0.0.1:$PUERTO;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 120s;
    }
}
EOF
  # se desactivan (sin borrarlos) los otros sitios que atendian el puerto 80
  DESACTIVADOS=()
  for sitio in /etc/nginx/sites-enabled/*; do
    [ -e "$sitio" ] || continue
    nombre="$(basename "$sitio")"
    [ "$nombre" = "paqrap" ] && continue
    if grep -qE '^\s*listen\s+(\[::\]:)?80\b' "$sitio"; then
      aviso "Se desactiva el sitio '$nombre' de nginx (configuracion activa que tenia):"
      grep -vE '^\s*#|^\s*$' "$sitio" | sed 's/^/      /'
      echo "$nombre -> $(readlink -f "$sitio")" >> "$DIR_CONF/nginx-sitios-desactivados.txt"
      rm -f "$sitio"
      DESACTIVADOS+=("$nombre")
    fi
  done
  ln -sf /etc/nginx/sites-available/paqrap /etc/nginx/sites-enabled/paqrap
  if ! nginx -t >/dev/null 2>&1; then
    nginx -t || true
    rm -f /etc/nginx/sites-enabled/paqrap
    for nombre in ${DESACTIVADOS[@]+"${DESACTIVADOS[@]}"}; do ln -sf "/etc/nginx/sites-available/$nombre" "/etc/nginx/sites-enabled/$nombre"; done
    error "La configuracion de nginx no es valida; se restauraron los sitios anteriores. PaqRap sigue en 127.0.0.1:$PUERTO."
  fi
  systemctl reload nginx
  sleep 1
  curl -fsS "http://127.0.0.1/api/salud" >/dev/null 2>&1 || error "nginx no esta entregando PaqRap en el puerto 80. Revise: sudo nginx -t y sudo journalctl -u nginx"
  ok "nginx publica PaqRap en el puerto 80"
fi

# 9) Resumen
IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
if [ "$CON_NGINX" -eq 1 ]; then
  ok "PaqRap esta listo: http://<nombre o IP publica de la VM>/   (dentro de la VM: http://${IP:-localhost}/)"
else
  ok "PaqRap esta listo: http://${IP:-localhost}:$PUERTO"
fi
echo "    Estado:    sudo systemctl status $SERVICIO"
echo "    Bitacora:  sudo journalctl -u $SERVICIO -f   (o $DIR_LOGS/paqrap.log)"
echo "    Volver a la version anterior: sudo bash $0 $DIR_APP/paqrap-app.jar.anterior"
if [ "$CON_NGINX" -eq 1 ] && [ -f "$DIR_CONF/nginx-sitios-desactivados.txt" ]; then
  echo "    Volver a la configuracion anterior de nginx (sitios en $DIR_CONF/nginx-sitios-desactivados.txt):"
  echo "      sudo rm /etc/nginx/sites-enabled/paqrap"
  sed -nE 's/^([^ ]+) -> (.+)$/      sudo ln -s \2 \/etc\/nginx\/sites-enabled\/\1/p' "$DIR_CONF/nginx-sitios-desactivados.txt" | sort -u
  echo "      sudo systemctl reload nginx"
fi
exit 0
