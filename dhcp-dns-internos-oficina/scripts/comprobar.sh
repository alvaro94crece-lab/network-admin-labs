#!/usr/bin/env bash
#
# comprobar.sh - verifica que DHCP y DNS hacen lo que pide el escenario
#
# Lanzalo cuando pc1 e inv1 ya hayan pedido IP (paso 8 del README en adelante).
# Cada linea es una comprobacion: OK si se cumple, FALLO si no, con lo
# que se ha obtenido realmente para poder tirar del hilo.
#
#   sudo ./comprobar.sh
#
# Autor: Alvaro Blanco Garay

if [[ $EUID -ne 0 ]]; then
    echo "hay que ejecutarlo como root (sudo)" >&2
    exit 1
fi

fallos=0

# comprobar <descripcion> <valor obtenido> <patron esperado (regex)>
comprobar() {
    if [[ $2 =~ $3 ]]; then
        printf '  OK     %-52s %s\n' "$1" "$2"
    else
        printf '  FALLO  %-52s %s\n' "$1" "${2:-(vacio)}"
        fallos=$((fallos + 1))
    fi
}

# IPv4 de eth0 en un equipo
ip_de()   { ip -n "$1" -4 -o addr show eth0 | awk '{print $4}' | head -1; }
gw_de()   { ip -n "$1" route show default | awk '{print $3}' | head -1; }
dns_de()  { awk '/^nameserver/ {print $2; exit}' "/etc/netns/$1/resolv.conf" 2>/dev/null; }
# primera linea de respuesta de dig (+short) o el estado si no hay respuesta
resolver() {
    local ns=$1; shift
    local r
    r=$(ip netns exec "$ns" dig +short +time=2 +tries=1 "$@" 2>/dev/null | tail -1)
    if [[ -z $r ]]; then
        r=$(ip netns exec "$ns" dig +time=2 +tries=1 "$@" 2>/dev/null \
            | grep -o 'status: [A-Z]*' | cut -d' ' -f2)
    fi
    echo "$r"
}

echo "== DHCP: oficina (pc1)"
comprobar "pc1 tiene IP de la oficina"      "$(ip_de pc1)"  '^192\.168\.10\.(20|1[0-9][0-9])/24$'
comprobar "gateway de pc1 es el router"     "$(gw_de pc1)"  '^192\.168\.10\.1$'
comprobar "DNS de pc1 es el servidor interno" "$(dns_de pc1)" '^192\.168\.20\.10$'

echo "== DHCP: invitados (inv1)"
comprobar "inv1 tiene IP de invitados"      "$(ip_de inv1)" '^192\.168\.30\.([1-9][0-9][0-9])/24$'
comprobar "gateway de inv1 es el router"    "$(gw_de inv1)" '^192\.168\.30\.1$'
comprobar "DNS de inv1 es el publico"       "$(dns_de inv1)" '^203\.0\.113\.53$'

echo "== DNS interno (desde pc1)"
comprobar "intranet.lan.example.com"        "$(resolver pc1 intranet.lan.example.com)" '^192\.168\.20\.10$'
comprobar "'intranet' a secas (search)"     "$(resolver pc1 +search intranet)"         '^192\.168\.20\.10$'
comprobar "inverso de 192.168.20.10"        "$(resolver pc1 -x 192.168.20.10)"         '^srv1\.lan\.example\.com\.$'
comprobar "nombre inexistente da NXDOMAIN"  "$(resolver pc1 noexiste.lan.example.com)" '^NXDOMAIN$'
comprobar "inverso de red privada ajena"    "$(resolver pc1 -x 192.168.50.7)"          '^NXDOMAIN$'
comprobar "reenvio: www.example.com"        "$(resolver pc1 www.example.com)"          '^203\.0\.113\.80$'

echo "== Lo que NO deberia pasar"
comprobar "intranet sigue apuntando a srv1"  "$(resolver pc1 intranet.lan.example.com)" '^192\.168\.20\.10$'
comprobar "el DNS publico no sabe lo interno" "$(resolver inv1 intranet.lan.example.com)" '^(REFUSED|NXDOMAIN)$'

echo
if [[ $fallos -eq 0 ]]; then
    echo "todo correcto"
else
    echo "$fallos comprobacion(es) con FALLO"
fi
exit "$fallos"
