#!/usr/bin/env bash
#
# desmontar.sh - borra todo lo que crea el lab
#
# Para los dnsmasq y dhclient que esten corriendo dentro de los equipos,
# borra los namespaces (y con ellos los cables veth) y limpia los
# ficheros temporales.
#
# Autor: Alvaro Blanco Garay

if [[ $EUID -ne 0 ]]; then
    echo "hay que ejecutarlo como root (sudo)" >&2
    exit 1
fi

for ns in r1 srv1 pc1 inv1 inet; do
    # ip netns pids devuelve los procesos que viven en ese namespace
    for pid in $(ip netns pids "$ns" 2>/dev/null); do
        kill "$pid" 2>/dev/null
    done
    ip netns del "$ns" 2>/dev/null
    rm -rf "/etc/netns/$ns"
done
rm -rf /tmp/lab-dhcp
echo "red desmontada"
