#!/usr/bin/env bash
#
# probar_red.sh - matriz de pruebas de conectividad
#
# Lanza una bateria de pruebas (ping y conexiones TCP) entre todos los
# equipos y compara el resultado con lo que deberia pasar segun la
# politica de firewall.nft.
#
#   sudo ./probar_red.sh
#
# La columna "esperado" es lo que deberia salir CON el firewall cargado.
# Si lo lanzas antes de cargarlo, lo normal es que salgan discrepancias:
# es justo lo que hay que ver en el paso 6 del README.

if [[ $EUID -ne 0 ]]; then
    echo "hay que ejecutarlo como root (sudo)" >&2
    exit 1
fi

# origen | destino | prueba (icmp o puerto tcp) | esperado | descripcion
PRUEBAS=(
  "pc1  192.168.10.12 icmp ok  misma VLAN (oficina-oficina)"
  "pc1  192.168.20.10 icmp ok  oficina -> servidor, ping"
  "pc1  192.168.20.10 80   ok  oficina -> intranet"
  "pc1  192.168.20.10 3306 no  oficina -> base de datos"
  "pc1  203.0.113.1   80   ok  oficina -> internet"
  "pc1  192.168.10.1  22   ok  oficina -> ssh del router"
  "srv1 192.168.10.11 icmp no  servidor -> oficina"
  "srv1 203.0.113.1   80   ok  servidor -> internet"
  "inv1 192.168.10.11 icmp no  invitados -> oficina"
  "inv1 192.168.20.10 80   no  invitados -> intranet"
  "inv1 192.168.30.1  22   no  invitados -> ssh del router"
  "inv1 192.168.30.1  icmp ok  invitados -> ping al gateway"
  "inv1 203.0.113.1   80   ok  invitados -> internet"
  "inet 192.168.20.10 80   no  internet -> intranet"
)

probar() {
    local ns=$1 ip=$2 tipo=$3
    if [[ $tipo == icmp ]]; then
        ip netns exec "$ns" ping -c1 -W1 "$ip" >/dev/null 2>&1
    else
        # /dev/tcp es una pseudo-ruta de bash: abrirla intenta una conexion
        # TCP. Si conecta, el puerto esta abierto y accesible.
        ip netns exec "$ns" timeout 2 bash -c "exec 3<>/dev/tcp/$ip/$tipo" 2>/dev/null
    fi
}

printf '%-5s %-15s %-5s  %-8s %-8s  %s\n' ORIG DESTINO PRUEBA ESPERADO RESULT. DESCRIPCION
printf '%.0s-' {1..80}; echo

fallos=0
for linea in "${PRUEBAS[@]}"; do
    read -r ns ip tipo esperado desc <<< "$linea"
    if probar "$ns" "$ip" "$tipo"; then res=ok; else res=no; fi
    marca=""
    if [[ $res != "$esperado" ]]; then
        marca="  <-- no coincide"
        fallos=$((fallos+1))
    fi
    printf '%-5s %-15s %-5s  %-8s %-8s  %s%s\n' "$ns" "$ip" "$tipo" "$esperado" "$res" "$desc" "$marca"
done

echo
if [[ $fallos -eq 0 ]]; then
    echo "todo cuadra con la politica"
else
    echo "$fallos prueba(s) no coinciden con la politica"
fi
