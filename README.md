# network-admin-labs

Laboratorios de diseño y administración de redes. Todo se monta con Linux (namespaces, bridges, nftables...), así que basta con una máquina virtual: no hace falta hardware de red ni simuladores.

## Labs

| Carpeta | De qué va |
|---|---|
| [vlans-firewall-oficina](vlans-firewall-oficina/README.md) | Segmentar una oficina en VLANs, router-on-a-stick, firewall entre zonas con nftables y NAT de salida |
| [dhcp-dns-internos-oficina](dhcp-dns-internos-oficina/README.md) | DHCP centralizado para varias redes con relay, reservas y DNS interno con dnsmasq; lectura de capturas DHCP y averías típicas |
