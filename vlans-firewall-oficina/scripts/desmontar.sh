#!/usr/bin/env bash
#
# desmontar.sh - borra todo lo que crea montar_red.sh
#
# Al borrar un namespace se borran tambien sus interfaces y, con ellas,
# el otro extremo de cada cable veth, asi que no hace falta ir una a una.

if [[ $EUID -ne 0 ]]; then
    echo "hay que ejecutarlo como root (sudo)" >&2
    exit 1
fi

for ns in sw r1 pc1 pc2 srv1 inv1 inet; do
    # matar lo que este corriendo dentro (los http.server)
    pids=$(ip netns pids "$ns" 2>/dev/null || true)
    [[ -n "$pids" ]] && kill $pids 2>/dev/null
    ip netns del "$ns" 2>/dev/null
done
rm -rf /tmp/lab-vlans
echo "red desmontada"
