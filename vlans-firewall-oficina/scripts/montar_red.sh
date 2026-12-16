#!/usr/bin/env bash
#
# montar_red.sh - monta la red de la oficina con network namespaces
#
# Hace de golpe lo mismo que los pasos 2 a 6 del README. Usalo si ya has
# hecho el lab a mano una vez, o si te has perdido y quieres partir de un
# estado limpio.
#
#   sudo ./montar_red.sh               switch + router (sin firewall)
#   sudo ./montar_red.sh --sin-router  solo el switch con las VLANs
#
# Para cargar el firewall despues:
#   sudo ip netns exec r1 nft -f firewall.nft
#
# Autor: Alvaro Blanco Garay

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "hay que ejecutarlo como root (sudo)" >&2
    exit 1
fi

CON_ROUTER=1
[[ "${1:-}" == "--sin-router" ]] && CON_ROUTER=0

DIR="$(cd "$(dirname "$0")" && pwd)"

# si ya hay algo montado, lo quitamos primero
"$DIR/desmontar.sh" >/dev/null 2>&1 || true

echo "[1/6] creando equipos (namespaces)"
for ns in sw r1 pc1 pc2 srv1 inv1 inet; do
    ip netns add "$ns"
    ip -n "$ns" link set lo up
done

# conectar <equipo> <interfaz en el equipo> <puerto del switch>
# Crea un cable (par veth) entre un equipo y el switch.
conectar() {
    ip link add "$2-$1" type veth peer name "$3"
    ip link set "$2-$1" netns "$1"
    ip -n "$1" link set "$2-$1" name "$2"
    ip link set "$3" netns sw
}

echo "[2/6] cableando"
conectar pc1  eth0 p1
conectar pc2  eth0 p2
conectar srv1 eth0 p3
conectar inv1 eth0 p4
conectar r1   eth0 p24

# cable entre el router y "internet"
ip link add wan0 type veth peer name eth0-inet
ip link set wan0 netns r1
ip link set eth0-inet netns inet
ip -n inet link set eth0-inet name eth0

echo "[3/6] configurando el switch (bridge con VLANs)"
ip -n sw link add br0 type bridge vlan_filtering 1
for p in p1 p2 p3 p4 p24; do
    ip -n sw link set "$p" master br0
    ip -n sw link set "$p" up
    # por defecto todos los puertos estan en la VLAN 1; la quitamos
    ip netns exec sw bridge vlan del dev "$p" vid 1
done
ip -n sw link set br0 up

# puertos de acceso: una sola VLAN, sin etiqueta
ip netns exec sw bridge vlan add dev p1 vid 10 pvid untagged
ip netns exec sw bridge vlan add dev p2 vid 10 pvid untagged
ip netns exec sw bridge vlan add dev p3 vid 20 pvid untagged
ip netns exec sw bridge vlan add dev p4 vid 30 pvid untagged

# puerto troncal hacia el router: las tres VLANs, etiquetadas
for v in 10 20 30; do
    ip netns exec sw bridge vlan add dev p24 vid "$v"
done

echo "[4/6] direccionando equipos"
#        equipo  ip               gateway
for linea in "pc1  192.168.10.11/24 192.168.10.1" \
             "pc2  192.168.10.12/24 192.168.10.1" \
             "srv1 192.168.20.10/24 192.168.20.1" \
             "inv1 192.168.30.50/24 192.168.30.1"; do
    read -r ns ipaddr gw <<< "$linea"
    ip -n "$ns" addr add "$ipaddr" dev eth0
    ip -n "$ns" link set eth0 up
    ip -n "$ns" route add default via "$gw"
done

# "internet": una IP publica y un servidor web
ip -n inet addr add 203.0.113.1/24 dev eth0
ip -n inet link set eth0 up

echo "[5/6] arrancando servicios de prueba"
mkdir -p /tmp/lab-vlans/{intranet,bd,internet}
echo "intranet de la oficina" > /tmp/lab-vlans/intranet/index.html
echo "esto no deberia verlo nadie desde fuera" > /tmp/lab-vlans/bd/index.html
echo "pagina publica en internet" > /tmp/lab-vlans/internet/index.html
# srv1:80 hace de intranet y srv1:3306 de base de datos (no es MySQL de
# verdad, solo un puerto abierto para poder comprobar si se llega o no)
ip netns exec srv1 python3 -m http.server 80   -d /tmp/lab-vlans/intranet >/dev/null 2>&1 &
ip netns exec srv1 python3 -m http.server 3306 -d /tmp/lab-vlans/bd       >/dev/null 2>&1 &
ip netns exec inet python3 -m http.server 80   -d /tmp/lab-vlans/internet >/dev/null 2>&1 &

if [[ $CON_ROUTER -eq 0 ]]; then
    echo "[6/6] router: omitido (--sin-router)"
    ip -n r1 link set eth0 down
    echo "listo. Cada VLAN esta aislada; nada sale de su VLAN."
    exit 0
fi

echo "[6/6] configurando el router (router-on-a-stick + salida a internet)"
ip -n r1 link set eth0 up
for v in 10 20 30; do
    ip -n r1 link add link eth0 name "eth0.$v" type vlan id "$v"
    ip -n r1 addr add "192.168.$v.1/24" dev "eth0.$v"
    ip -n r1 link set "eth0.$v" up
done
ip -n r1 addr add 203.0.113.2/24 dev wan0
ip -n r1 link set wan0 up
ip -n r1 route add default via 203.0.113.1
ip netns exec r1 sysctl -qw net.ipv4.ip_forward=1

# puerto 22 en el router para simular su SSH de administracion (igual que
# antes, solo un puerto que escucha; no hace falta un sshd real)
ip netns exec r1 python3 -m http.server 22 -d /tmp/lab-vlans >/dev/null 2>&1 &

sleep 1
echo "listo. El router enruta entre VLANs pero SIN firewall ni NAT todavia."
