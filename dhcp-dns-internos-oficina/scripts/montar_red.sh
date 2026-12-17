#!/usr/bin/env bash
#
# montar_red.sh - monta la red del lab (equipos, cables, IPs fijas y NAT)
#
# Hace de golpe el paso 1 del README. NO arranca ningun dnsmasq ni pide
# IP por DHCP: eso es justo lo que hay que hacer a mano en los pasos
# siguientes. Los PCs se quedan con la interfaz levantada pero sin IP.
#
#   sudo ./montar_red.sh
#
# Autor: Alvaro Blanco Garay

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "hay que ejecutarlo como root (sudo)" >&2
    exit 1
fi

DIR="$(cd "$(dirname "$0")" && pwd)"

# si ya hay algo montado, lo quitamos primero
"$DIR/desmontar.sh" >/dev/null 2>&1 || true

echo "[1/5] creando equipos (namespaces)"
for ns in r1 srv1 pc1 inv1 inet; do
    ip netns add "$ns"
    ip -n "$ns" link set lo up
    # resolv.conf propio de cada equipo. "ip netns exec" lo monta encima
    # de /etc/resolv.conf al entrar, asi lo que escriba dhclient se queda
    # en el equipo y no toca el DNS de tu maquina.
    mkdir -p "/etc/netns/$ns"
    : > "/etc/netns/$ns/resolv.conf"
done

# conectar <equipo> <mac> <interfaz en el router>
# Un cable (par veth) entre el equipo y el router. Dentro del equipo la
# interfaz se llama eth0. La MAC se fija para que las reservas DHCP del
# lab funcionen siempre igual (02:... es un rango de MACs "locales", que
# no pertenece a ningun fabricante).
conectar() {
    ip link add "eth0-$1" type veth peer name "$3"
    ip link set "eth0-$1" netns "$1"
    ip -n "$1" link set "eth0-$1" name eth0
    ip -n "$1" link set eth0 address "$2"
    ip -n "$1" link set eth0 up
    ip link set "$3" netns r1
}

echo "[2/5] cableando"
conectar pc1  02:00:00:aa:10:01 lan-ofi
conectar srv1 02:00:00:aa:20:10 lan-srv
conectar inv1 02:00:00:aa:30:01 lan-inv

ip link add wan0 type veth peer name eth0-inet
ip link set wan0 netns r1
ip link set eth0-inet netns inet
ip -n inet link set eth0-inet name eth0
ip -n inet link set eth0 up

echo "[3/5] configurando el router"
ip -n r1 addr add 192.168.10.1/24 dev lan-ofi
ip -n r1 addr add 192.168.20.1/24 dev lan-srv
ip -n r1 addr add 192.168.30.1/24 dev lan-inv
ip -n r1 addr add 203.0.113.2/24  dev wan0
for i in lan-ofi lan-srv lan-inv wan0; do ip -n r1 link set "$i" up; done
ip -n r1 route add default via 203.0.113.1
ip netns exec r1 sysctl -qw net.ipv4.ip_forward=1

# NAT de salida, igual que en el lab de VLANs. Sin esto "internet" no
# sabria devolver las respuestas a las redes privadas.
ip netns exec r1 nft -f - <<'EOF'
table ip nat {
    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        oifname "wan0" masquerade
    }
}
EOF

echo "[4/5] IPs fijas: servidor e internet"
# El servidor DHCP/DNS es lo unico de la LAN con IP fija: no puede
# pedirse la IP a si mismo.
ip -n srv1 addr add 192.168.20.10/24 dev eth0
ip -n srv1 route add default via 192.168.20.1

# "internet": el gateway del proveedor (.1) y un DNS publico (.53)
ip -n inet addr add 203.0.113.1/24  dev eth0
ip -n inet addr add 203.0.113.53/24 dev eth0

echo "[5/5] carpeta de trabajo /tmp/lab-dhcp (logs y leases)"
mkdir -p /tmp/lab-dhcp
chmod 777 /tmp/lab-dhcp

echo "listo. pc1 e inv1 tienen la interfaz levantada pero SIN IP."
