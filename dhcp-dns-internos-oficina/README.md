# DHCP centralizado con relay y DNS interno con dnsmasq

Segundo lab de la oficina. En el anterior se separó la red en VLANs y se pusieron las IPs a mano; aquí cada equipo va a pedir su IP por DHCP a un único servidor que está en la red de servidores, y ese mismo servidor hará de DNS interno para que la gente escriba `intranet` en vez de `192.168.20.10`.

La parte que más se pregunta (y la que más falla en la vida real) es el relay: por qué un DHCP en otra red no recibe nada hasta que el router reenvía las peticiones, y cómo sabe el servidor de qué red le viene cada una.

Nivel: intermedio. Conviene haber hecho [vlans-firewall-oficina](../vlans-firewall-oficina/README.md) o al menos tener claro qué es un gateway y por qué un broadcast no sale de su red.

## El escenario

La oficina ya tiene tres redes: OFICINA (`192.168.10.0/24`), SERVIDORES (`192.168.20.0/24`) e INVITADOS (`192.168.30.0/24`). Ahora mismo cada PC tiene la IP escrita a mano y hay una hoja de cálculo con quién tiene cuál. Ya ha pasado dos veces que alguien copia la configuración de otro equipo y se pisan la IP.

Te piden:

- un solo servidor DHCP para todas las redes, en `srv1` (`192.168.20.10`), y no uno por red;
- que los puestos reciban también el DNS interno y el dominio `lan.example.com`, y que `intranet` funcione escrito a secas;
- que el PC de contabilidad tenga siempre la misma IP (lo usa un programa de facturación que tiene la IP apuntada);
- que el wifi de invitados reciba IP con concesiones cortas y un DNS público, y que nada de lo que conecte un invitado acabe en el DNS interno.

Y hay preguntas que te van a hacer cuando lo presentes (las respuestas están en [SOLUCION.md](SOLUCION.md), pero intenta contestarlas tú primero):

1. Si el servidor DHCP está en otra red, ¿por qué un PC no consigue IP y qué hay que tocar en el router?
2. Cuando la petición llega reenviada, ¿cómo sabe el servidor de qué rango darle la IP?
3. ¿Por qué el OFFER tarda unos 3 segundos en llegar?
4. ¿Qué pasaría si una visita llama a su portátil `intranet` y no hubiéramos puesto `dhcp-ignore-names`?
5. El `DHCPRELEASE` no pasa por el relay. ¿Por qué, y qué consecuencia tiene si luego pones un firewall?

## El diseño

```
                     inet  203.0.113.1 (gateway)
                           203.0.113.53 (DNS "publico")
                            │
                            │ wan0 203.0.113.2
                   ┌────────┴────────┐
                   │       r1        │  router + relay DHCP
                   └──┬─────┬─────┬──┘
           lan-ofi .1 │     │     │ lan-inv .1
                      │     │     │
                    pc1     │    inv1
                 (DHCP)     │   (DHCP)
              192.168.10.x  │  192.168.30.x
                            │ lan-srv .1
                          srv1  192.168.20.10 (fija)
                          dnsmasq: DHCP + DNS
```

| Red | Rango dinámico | Lease | Gateway | DNS que se reparte |
|---|---|---|---|---|
| OFICINA 192.168.10.0/24 | .100 a .199 | 8 h | 192.168.10.1 | 192.168.20.10 (interno) |
| INVITADOS 192.168.30.0/24 | .100 a .250 | 1 h | 192.168.30.1 | 203.0.113.53 (público) |
| SERVIDORES 192.168.20.0/24 | sin DHCP, IPs fijas | | 192.168.20.1 | |

Las reservas van fuera del rango dinámico (el PC de contabilidad será la `.20`). Así nunca hay que preocuparse de que el servidor ya haya dado esa IP a otro antes de crear la reserva.

Una diferencia con el lab anterior: aquí no hay switch. Cada red es un cable directo entre el equipo y el router, como si cada VLAN tuviera un solo puesto. Para DHCP da igual (el broadcast llega al router igual) y así el lab funciona también en máquinas donde no se pueden crear bridges.

## Requisitos

- Una VM con Debian 12 o Ubuntu 22.04/24.04 y permisos de root. No hace falta módulo de bridge ni de VLAN, solo network namespaces y pares veth.
- Paquetes:

```bash
sudo apt install iproute2 nftables dnsmasq-base isc-dhcp-client dnsutils tcpdump iputils-ping
```

Ojo con instalar `dnsmasq` en vez de `dnsmasq-base`: el paquete completo arranca un servicio que se pone a escuchar en el puerto 53 de tu VM y en Ubuntu choca con `systemd-resolved`. Aquí solo queremos el binario.

`isc-dhcp-client` (`dhclient`) está abandonado por ISC desde 2022, pero sigue en los repos y su salida con `-v` es la más clara para aprender. Al final del lab hay un reto para hacerlo con otro cliente.

Todo pasa dentro de namespaces: tu VM no recibe ninguna IP ni cambia de DNS. Los logs y las concesiones se guardan en `/tmp/lab-dhcp`.

## Qué hay en la carpeta

| Fichero | Para qué |
|---|---|
| `scripts/montar_red.sh` | Crea los equipos, los cables, las IPs fijas del router, del servidor y de "internet", y el NAT. No arranca ningún dnsmasq. |
| `scripts/comprobar.sh` | Batería de comprobaciones de DHCP y DNS. Dice OK o FALLO y qué ha obtenido. |
| `scripts/desmontar.sh` | Lo borra todo. |
| `config/dnsmasq-servidor.conf` | DHCP y DNS central (en `srv1`). Es el fichero importante del lab. |
| `config/dnsmasq-relay.conf` | Relay DHCP (en `r1`). |
| `config/dnsmasq-internet.conf` | DNS "público" de juguete (en `inet`). |
| `config/dhclient-pc1.conf`, `config/dhclient-inv1.conf` | Configuración del cliente DHCP de cada equipo (sobre todo, el nombre con el que se presenta). |

Todos los comandos se lanzan desde la carpeta del lab (`dhcp-dns-internos-oficina/`). Ahí van las salidas reales que obtuve al probarlo; las horas, los `xid` y los tiempos de renovación te saldrán distintos.

---

## Paso 1. Montar la red

```bash
sudo ./scripts/montar_red.sh
```

```
[1/5] creando equipos (namespaces)
[2/5] cableando
[3/5] configurando el router
[4/5] IPs fijas: servidor e internet
[5/5] carpeta de trabajo /tmp/lab-dhcp (logs y leases)
listo. pc1 e inv1 tienen la interfaz levantada pero SIN IP.
```

El script hace lo mismo que se hizo a mano en el lab anterior, así que no lo repito aquí: léelo, está comentado. Hay dos cosas nuevas que conviene entender.

La primera son las MAC fijas (`02:00:00:aa:10:01` para `pc1`). Un par veth se crea con una MAC aleatoria, y las reservas DHCP van por MAC: si cambiara cada vez que montas la red, la reserva del paso 9 no funcionaría. El `02` del principio marca la dirección como "administrada localmente", que es el rango reservado para MACs que no son de ningún fabricante.

La segunda es `/etc/netns/<equipo>/resolv.conf`. Cuando haces `ip netns exec pc1 <comando>`, si existe ese fichero, `ip` lo monta encima de `/etc/resolv.conf` solo para ese comando. Por eso, cuando `dhclient` escriba el DNS que le da el servidor, lo escribirá en el `resolv.conf` de `pc1` y no en el de tu VM.

Comprueba cómo ha quedado el router:

```bash
sudo ip -n r1 -br addr
sudo ip -n pc1 -br addr
```

```
lo               UNKNOWN        127.0.0.1/8 
lan-ofi@if20     UP             192.168.10.1/24 
lan-srv@if22     UP             192.168.20.1/24 
lan-inv@if24     UP             192.168.30.1/24 
wan0@if25        UP             203.0.113.2/24 
lo               UNKNOWN        127.0.0.1/8 
eth0@if19        UP             
```

`pc1` tiene la interfaz levantada pero sin IP, que es lo que toca.

## Paso 2. El DNS "de internet"

Antes del DNS interno hace falta algo a lo que reenviarle lo que no sea nuestro. En `inet` arrancamos un dnsmasq que solo conoce `example.com`:

```bash
sudo ip netns exec inet dnsmasq --conf-file=config/dnsmasq-internet.conf
sudo ip netns exec inet dig +noall +answer @203.0.113.53 www.example.com
sudo ip netns exec inet dig +noall +comments @203.0.113.53 intranet.lan.example.com | grep status
```

```
www.example.com.	0	IN	A	203.0.113.80
;; ->>HEADER<<- opcode: QUERY, status: REFUSED, id: 65373
```

Sabe `www.example.com` y rechaza lo demás. Lo importante para luego: este DNS no sabe nada de `lan.example.com`, igual que un DNS público real no sabe nada de la red interna de nadie.

`dnsmasq` sin `--no-daemon` se va a segundo plano él solo, así que el prompt vuelve enseguida. Si algo no arranca, mira `/tmp/lab-dhcp/dnsmasq-internet.log`.

## Paso 3. El servidor DHCP y DNS

Abre `config/dnsmasq-servidor.conf` y léelo entero antes de seguir. Lo resumo por bloques.

En el bloque general, `interface=eth0` y `bind-interfaces` hacen que solo escuche en su red, y `no-resolv` y `no-hosts` hacen que ignore el `/etc/resolv.conf` y el `/etc/hosts` de la máquina. Esto último no es solo cosa del lab: en un servidor DNS quieres que todo lo que responde esté en su configuración y no dependa de lo que alguien haya dejado en `/etc/hosts`.

En el bloque DNS:

- `server=203.0.113.53` es a quién se reenvía lo que no es nuestro.
- `local=/lan.example.com/` dice que de esa zona respondemos nosotros y, si un nombre no existe, contestamos `NXDOMAIN` sin preguntar fuera.
- `domain-needed` y `bogus-priv` evitan reenviar a internet nombres sin dominio y consultas inversas de redes privadas. Las dos cosas solo sirven para filtrar información de la red interna.
- `host-record` crea a la vez el registro A y el PTR (inverso). `cname` crea alias: los usuarios usan `intranet`, que apunta a `srv1`. Si mañana la intranet cambia de servidor, se toca una línea.

Sobre el dominio: se usa `lan.example.com` porque en el lab no se puede usar un dominio real. En una empresa sería un subdominio de un dominio que la empresa tenga registrado, por ejemplo `lan.empresa.es`. Lo que no conviene es inventarse uno (`.local`, `.lan`, `.corp`): `.local` choca con mDNS y los demás pueden acabar existiendo o filtrándose a los DNS públicos.

En el bloque DHCP, cada `dhcp-range` lleva una etiqueta con `set:` y luego cada `dhcp-option` se aplica solo a una etiqueta con `tag:`. Fíjate en el comentario sobre el router: dnsmasq, si no le dices nada, se anuncia a sí mismo como gateway y como DNS. Con el servidor en otra red eso daría a los PCs un gateway (`192.168.20.10`) que ni siquiera está en su red.

Antes de arrancar, comprueba la sintaxis. Es un hábito que ahorra mucho tiempo:

```bash
sudo ip netns exec srv1 dnsmasq --test --conf-file=config/dnsmasq-servidor.conf
```

```
dnsmasq: syntax check OK.
```

Arráncalo y mira en qué escucha:

```bash
sudo ip netns exec srv1 dnsmasq --conf-file=config/dnsmasq-servidor.conf
sudo ip netns exec srv1 ss -lunp
```

```
State  Recv-Q Send-Q Local Address:Port Peer Address:PortProcess
UNCONN 0      0          127.0.0.1:53        0.0.0.0:*    
UNCONN 0      0      192.168.20.10:53        0.0.0.0:*    
UNCONN 0      0       0.0.0.0%eth0:67        0.0.0.0:*    
```

(he recortado la columna del proceso). DNS en el 53 de su IP y DHCP en el 67, atado a `eth0`. El arranque queda en el log:

```bash
grep -v "compile time" /tmp/lab-dhcp/dnsmasq-servidor.log
```

```
dnsmasq[1303]: started, version 2.91 cachesize 150
dnsmasq-dhcp[1303]: DHCP, IP range 192.168.30.100 -- 192.168.30.250, lease time 1h
dnsmasq-dhcp[1303]: DHCP, IP range 192.168.10.100 -- 192.168.10.199, lease time 8h
dnsmasq-dhcp[1303]: DHCP, sockets bound exclusively to interface eth0
dnsmasq[1303]: using nameserver 203.0.113.53#53
dnsmasq[1303]: using only locally-known addresses for lan.example.com
dnsmasq[1303]: cleared cache
```

Lo de `using only locally-known addresses for lan.example.com` es el `local=` haciendo su trabajo.

## Paso 4. Pedir IP sin relay (y ver que no funciona)

Este paso es para romperlo a propósito. El servidor está arrancado y el router enruta, así que parecería que `pc1` debería conseguir IP.

En una terminal, captura en el lado de la oficina del router:

```bash
sudo ip netns exec r1 tcpdump -n -i lan-ofi port 67
```

En otra, pide IP desde `pc1`. Con `timeout 8` cortamos a los 8 segundos, porque si no `dhclient` se queda un minuto insistiendo:

```bash
sudo ip netns exec pc1 timeout 8 dhclient -d -v -cf config/dhclient-pc1.conf \
    -pf /tmp/lab-dhcp/dhclient-pc1.pid -lf /tmp/lab-dhcp/dhclient-pc1.leases eth0
```

Opciones: `-d` se queda en primer plano, `-v` cuenta lo que hace, `-cf` es su fichero de configuración, `-pf` y `-lf` son dónde guarda su PID y sus concesiones (así no se mezclan con los de tu VM).

```
DHCPDISCOVER on eth0 to 255.255.255.255 port 67 interval 3 (xid=0xa7df006e)
DHCPDISCOVER on eth0 to 255.255.255.255 port 67 interval 3 (xid=0xa7df006e)
DHCPDISCOVER on eth0 to 255.255.255.255 port 67 interval 3 (xid=0xa7df006e)
```

Y en la captura:

```
15:30:22.295761 IP 0.0.0.0.68 > 255.255.255.255.67: BOOTP/DHCP, Request from 02:00:00:aa:10:01, length 300
15:30:25.834433 IP 0.0.0.0.68 > 255.255.255.255.67: BOOTP/DHCP, Request from 02:00:00:aa:10:01, length 300
15:30:28.101400 IP 0.0.0.0.68 > 255.255.255.255.67: BOOTP/DHCP, Request from 02:00:00:aa:10:01, length 300
```

Los DISCOVER llegan al router y se quedan ahí. Fíjate en el origen y el destino: `0.0.0.0` porque el PC todavía no tiene IP, y `255.255.255.255` porque no sabe a quién preguntar. Un router no reenvía broadcasts a otras redes (si lo hiciera, un broadcast recorrería toda la empresa), así que el servidor nunca lo ve. Puedes comprobarlo: el log del servidor no tiene ni una línea nueva.

## Paso 5. El relay en el router

La solución es un agente de reenvío DHCP (relay, o `ip helper-address` en Cisco). Escucha los broadcast DHCP en cada red y se los manda al servidor por unicast, como un paquete normal que sí se enruta. Mira `config/dnsmasq-relay.conf`: son dos líneas `dhcp-relay=` y `port=0` para que este dnsmasq no haga de DNS.

```bash
sudo ip netns exec r1 dnsmasq --conf-file=config/dnsmasq-relay.conf
tail -2 /tmp/lab-dhcp/dnsmasq-relay.log
```

```
dnsmasq-dhcp[1885]: DHCP relay from 192.168.30.1 to 192.168.20.10
dnsmasq-dhcp[1885]: DHCP relay from 192.168.10.1 to 192.168.20.10
```

Ahora sí, pide IP (esta vez sin `-d`, para que `dhclient` se quede en segundo plano renovando como haría en un PC):

```bash
sudo ip netns exec pc1 dhclient -v -cf config/dhclient-pc1.conf \
    -pf /tmp/lab-dhcp/dhclient-pc1.pid -lf /tmp/lab-dhcp/dhclient-pc1.leases eth0
```

```
DHCPDISCOVER on eth0 to 255.255.255.255 port 67 interval 3 (xid=0x78e1944a)
DHCPOFFER of 192.168.10.197 from 192.168.10.1
DHCPREQUEST for 192.168.10.197 on eth0 to 255.255.255.255 port 67 (xid=0x4a94e178)
DHCPACK of 192.168.10.197 from 192.168.10.1 (xid=0x78e1944a)
bound to 192.168.10.197 -- renewal in 11741 seconds.
```

Es el intercambio DORA: Discover (¿hay algún servidor?), Offer (te ofrezco esta IP), Request (la quiero) y Ack (es tuya). El `from 192.168.10.1` es el relay: el PC ni sabe que el servidor está en otra red.

Lo que ha recibido el PC:

```bash
sudo ip -n pc1 -4 addr show eth0
sudo ip -n pc1 route
cat /etc/netns/pc1/resolv.conf
```

```
    inet 192.168.10.197/24 brd 192.168.10.255 scope global dynamic eth0
       valid_lft 28795sec preferred_lft 28795sec
default via 192.168.10.1 dev eth0 
192.168.10.0/24 dev eth0 proto kernel scope link src 192.168.10.197 
domain lan.example.com
search lan.example.com
nameserver 192.168.20.10
```

IP, máscara, gateway, DNS y dominio de búsqueda, todo de una vez. `valid_lft` es lo que le queda a la concesión: 8 horas menos los segundos que han pasado.

Un detalle curioso: si repites el lab, `pc1` vuelve a recibir la `.197`. dnsmasq calcula la primera IP que prueba a partir de la MAC, así que un equipo tiende a recibir siempre la misma aunque se pierda el fichero de concesiones.

## Paso 6. El relay por dentro

Repite la petición capturando a la vez en las dos patas del router. Primero suelta la IP que tienes (`-r` manda un DHCPRELEASE y para el `dhclient` que estaba corriendo):

```bash
sudo ip netns exec pc1 dhclient -r -cf config/dhclient-pc1.conf \
    -pf /tmp/lab-dhcp/dhclient-pc1.pid -lf /tmp/lab-dhcp/dhclient-pc1.leases eth0
```

Luego, en dos terminales:

```bash
sudo ip netns exec r1 tcpdump -n -i lan-ofi port 67 or port 68
sudo ip netns exec r1 tcpdump -n -v -i lan-srv port 67
```

y vuelve a lanzar el `dhclient` del paso 5. Lado oficina:

```
15:34:18.444043 IP 0.0.0.0.68 > 255.255.255.255.67: BOOTP/DHCP, Request from 02:00:00:aa:10:01, length 300
15:34:21.449534 IP 192.168.10.1.67 > 192.168.10.197.68: BOOTP/DHCP, Reply, length 309
15:34:21.449769 IP 0.0.0.0.68 > 255.255.255.255.67: BOOTP/DHCP, Request from 02:00:00:aa:10:01, length 300
15:34:21.450471 IP 192.168.10.1.67 > 192.168.10.197.68: BOOTP/DHCP, Reply, length 309
```

Lado servidores, con `-v` para ver el contenido (solo el Discover y el Offer; el Request y el Ack son casi iguales):

```
15:34:18.444219 IP (tos 0xc0, ttl 64, id 55904, offset 0, flags [none], proto UDP (17), length 328)
    192.168.10.1.67 > 192.168.20.10.67: BOOTP/DHCP, Request from 02:00:00:aa:10:01, length 300, hops 1, xid 0x9609b536, Flags [none]
	  Gateway-IP 192.168.10.1
	  Client-Ethernet-Address 02:00:00:aa:10:01
	  Vendor-rfc1048 Extensions
	    Magic Cookie 0x63825363
	    DHCP-Message (53), length 1: Discover
	    Hostname (12), length 3: "pc1"
	    Parameter-Request (55), length 6: 
	      Subnet-Mask (1), BR (28), Default-Gateway (3), Domain-Name (15)
	      Domain-Name-Server (6), Unknown (119)
15:34:21.449210 IP (tos 0xc0, ttl 64, id 35257, offset 0, flags [none], proto UDP (17), length 337)
    192.168.20.10.67 > 192.168.10.1.67: BOOTP/DHCP, Reply, length 309, hops 1, xid 0x9609b536, Flags [none]
	  Your-IP 192.168.10.197
	  Server-IP 192.168.20.10
	  Gateway-IP 192.168.10.1
	  Client-Ethernet-Address 02:00:00:aa:10:01
	  Vendor-rfc1048 Extensions
	    Magic Cookie 0x63825363
	    DHCP-Message (53), length 1: Offer
	    Server-ID (54), length 4: 192.168.20.10
	    Lease-Time (51), length 4: 28800
	    RN (58), length 4: 14400
	    RB (59), length 4: 25200
	    Subnet-Mask (1), length 4: 255.255.255.0
	    BR (28), length 4: 192.168.10.255
	    Domain-Name (15), length 15: "lan.example.com"
	    Domain-Name-Server (6), length 4: 192.168.20.10
	    Default-Gateway (3), length 4: 192.168.10.1
```

Esta captura es la que hay que saber leer:

- El broadcast de la oficina se ha convertido en un unicast `192.168.10.1 → 192.168.20.10`, puerto 67 a 67, y `hops 1` indica que ha pasado por un relay.
- `Gateway-IP 192.168.10.1` es el campo **giaddr**. Lo rellena el relay con su IP en la red del cliente. Con eso el servidor sabe dos cosas: de qué red viene la petición (y por tanto qué `dhcp-range` usar) y a quién mandar la respuesta.
- `Hostname (12): "pc1"` sale de `send host-name` en `dhclient-pc1.conf`. Es lo que se registrará en el DNS.
- `Parameter-Request (55)` es la lista de cosas que pide el cliente; el `Unknown (119)` es la búsqueda de dominios (domain-search), que esta versión de tcpdump no sabe nombrar.
- En la respuesta, `Lease-Time 28800` son las 8 horas, `RN` (T1, 4 h) es cuándo intentará renovar hablando directamente con el servidor y `RB` (T2, 7 h) cuándo, si no ha podido, volverá a preguntar por broadcast a cualquiera.

Mira también las marcas de tiempo: entre el Discover (`:18`) y el Offer (`:21`) pasan 3 segundos. No es el relay. Antes de ofrecer una IP, dnsmasq le hace ping para asegurarse de que nadie la está usando ya (un equipo con IP fija puesta a mano, por ejemplo) y espera la respuesta. Si contestara, elegiría otra. Se puede quitar con `no-ping`, pero en una red donde todavía quedan IPs puestas a mano es justo lo que te salva.

El log del servidor (`log-dhcp`) cuenta lo mismo desde dentro:

```bash
grep -E "available|provides|DHCPDISCOVER|tags|DHCPOFFER|DHCPACK" /tmp/lab-dhcp/dnsmasq-servidor.log
```

```
dnsmasq-dhcp[2550]: 2517218614 available DHCP range: 192.168.10.100 -- 192.168.10.199
dnsmasq-dhcp[2550]: 2517218614 client provides name: pc1
dnsmasq-dhcp[2550]: 2517218614 DHCPDISCOVER(eth0) 02:00:00:aa:10:01 
dnsmasq-dhcp[2550]: 2517218614 tags: oficina, eth0
dnsmasq-dhcp[2550]: 2517218614 DHCPOFFER(eth0) 192.168.10.197 02:00:00:aa:10:01 
dnsmasq-dhcp[2550]: 2517218614 available DHCP range: 192.168.10.100 -- 192.168.10.199
dnsmasq-dhcp[2550]: 2517218614 client provides name: pc1
dnsmasq-dhcp[2550]: 2517218614 tags: oficina, eth0
dnsmasq-dhcp[2550]: 2517218614 DHCPACK(eth0) 192.168.10.197 02:00:00:aa:10:01 pc1
```

`tags: oficina` confirma que ha elegido el rango por el giaddr y que se le aplicarán las opciones de `tag:oficina`.

## Paso 7. Invitados

Lo mismo desde `inv1`. Su `dhclient-inv1.conf` se presenta como `intranet` a propósito, para ver qué hace el servidor con un nombre que intenta suplantar uno interno:

```bash
sudo ip netns exec inv1 dhclient -v -cf config/dhclient-inv1.conf \
    -pf /tmp/lab-dhcp/dhclient-inv1.pid -lf /tmp/lab-dhcp/dhclient-inv1.leases eth0
cat /etc/netns/inv1/resolv.conf
```

```
bound to 192.168.30.233 -- renewal in 1413 seconds.
nameserver 203.0.113.53
```

Concesión corta (una hora, renovará a la media hora más o menos) y DNS público. No hay `domain` ni `search` porque el `domain=` del servidor solo cubre las redes 10 y 20.

Ahora el fichero de concesiones del servidor, que es donde se mira quién tiene qué:

```bash
cat /tmp/lab-dhcp/dnsmasq.leases
```

```
1797521456 02:00:00:aa:30:01 192.168.30.233 * *
1797546641 02:00:00:aa:10:01 192.168.10.197 pc1 *
```

Columnas: caducidad (segundos desde 1970; `date -d @1797546641` para leerla), MAC, IP, nombre e identificador de cliente. El invitado aparece con nombre `*` aunque en el log se ve `client provides name: intranet`. Eso es `dhcp-ignore-names=tag:invitados`: el nombre se recibe y se descarta.

## Paso 8. El DNS interno

Desde `pc1`, que usa `192.168.20.10` como DNS:

```bash
sudo ip netns exec pc1 dig +noall +answer intranet.lan.example.com
sudo ip netns exec pc1 dig +noall +answer pc1.lan.example.com
sudo ip netns exec pc1 dig +noall +answer -x 192.168.10.197
sudo ip netns exec pc1 dig +noall +answer www.example.com
```

```
intranet.lan.example.com. 0	IN	CNAME	srv1.lan.example.com.
srv1.lan.example.com.	0	IN	A	192.168.20.10
pc1.lan.example.com.	0	IN	A	192.168.10.197
197.10.168.192.in-addr.arpa. 0	IN	PTR	pc1.lan.example.com.
www.example.com.	0	IN	A	203.0.113.80
```

La segunda y la tercera son lo que hace cómodo tener DHCP y DNS en el mismo servidor: `pc1` se ha registrado solo, con A y PTR, en cuanto ha recibido la IP. En una red con DHCP y DNS separados esto se hace con actualizaciones dinámicas (DDNS), que es más trabajo.

Ahora `intranet` a secas, que es como lo escribe la gente:

```bash
sudo ip netns exec pc1 dig +noall +comments intranet | grep status
sudo ip netns exec pc1 dig +short +search intranet
sudo ip netns exec pc1 getent hosts intranet
```

```
;; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 59238
srv1.lan.example.com.
192.168.20.10
192.168.20.10   srv1.lan.example.com intranet.lan.example.com
```

Ojo con esto, que confunde mucho: `dig` no usa la lista `search` de `resolv.conf` salvo que se lo pidas con `+search`, así que pregunta literalmente por `intranet.` y el servidor dice que no existe (y no lo reenvía fuera, gracias a `domain-needed`). Los programas normales (`getent`, `ping`, `curl`, el navegador) pasan por la librería del sistema, que sí añade `lan.example.com`. Cuando alguien te diga "con dig no resuelve pero el ping sí", casi siempre es esto.

Con `log-queries` activado, el servidor deja rastro de cada consulta y de qué ha hecho con ella:

```bash
grep -E "query|config|forwarded|reply" /tmp/lab-dhcp/dnsmasq-servidor.log | head -12
```

```
dnsmasq[1303]: query[A] intranet from 192.168.10.197
dnsmasq[1303]: config intranet is NXDOMAIN
dnsmasq[1303]: query[A] intranet.lan.example.com from 192.168.10.197
dnsmasq[1303]: config intranet.lan.example.com is <CNAME>
dnsmasq[1303]: config srv1.lan.example.com is 192.168.20.10
dnsmasq[1303]: query[A] pc1.lan.example.com from 192.168.10.197
dnsmasq[1303]: query[A] www.example.com from 192.168.10.197
dnsmasq[1303]: forwarded www.example.com to 203.0.113.53
dnsmasq[1303]: reply www.example.com is 203.0.113.80
dnsmasq[1303]: query[A] noexiste.lan.example.com from 192.168.10.197
dnsmasq[1303]: config noexiste.lan.example.com is NXDOMAIN
```

`config` es que lo ha respondido él con su configuración; `forwarded` y `reply` es que lo ha preguntado fuera. Ni `intranet` ni `noexiste.lan.example.com` salen hacia `203.0.113.53`, que es lo que se buscaba con `local=` y `domain-needed`.

Desde el invitado, en cambio:

```bash
sudo ip netns exec inv1 dig +noall +comments intranet.lan.example.com | grep status
```

```
;; ->>HEADER<<- opcode: QUERY, status: REFUSED, id: 19198
```

Pregunta al DNS público y este no sabe nada de la red interna. Ahora pasa la batería completa:

```bash
sudo ./scripts/comprobar.sh
```

```
== DHCP: oficina (pc1)
  OK     pc1 tiene IP de la oficina                           192.168.10.197/24
  OK     gateway de pc1 es el router                          192.168.10.1
  OK     DNS de pc1 es el servidor interno                    192.168.20.10
== DHCP: invitados (inv1)
  OK     inv1 tiene IP de invitados                           192.168.30.233/24
  OK     gateway de inv1 es el router                         192.168.30.1
  OK     DNS de inv1 es el publico                            203.0.113.53
== DNS interno (desde pc1)
  OK     intranet.lan.example.com                             192.168.20.10
  OK     'intranet' a secas (search)                          192.168.20.10
  OK     inverso de 192.168.20.10                             srv1.lan.example.com.
  OK     nombre inexistente da NXDOMAIN                       NXDOMAIN
  OK     inverso de red privada ajena                         NXDOMAIN
  OK     reenvio: www.example.com                             203.0.113.80
== Lo que NO deberia pasar
  OK     intranet sigue apuntando a srv1                      192.168.20.10
  OK     el DNS publico no sabe lo interno                    REFUSED

todo correcto
```

Una cosa importante que el script no comprueba: si desde `inv1` preguntas directamente al servidor interno (`dig @192.168.20.10 intranet.lan.example.com`), te contesta. Repartir un DNS público a los invitados no les impide usar otro. Eso se arregla en el router con un firewall, como en el lab anterior; está en los retos.

## Paso 9. Reserva para el PC de contabilidad

Edita `config/dnsmasq-servidor.conf` y descomenta la última línea:

```
dhcp-host=02:00:00:aa:10:01,pc-contabilidad,192.168.10.20,24h
```

MAC, nombre que tendrá en el DNS (manda sobre el que envíe el cliente), IP y duración de la concesión. Una reserva sigue siendo DHCP: el equipo pide IP como siempre y el servidor le da siempre la misma. Es mejor que ponerla fija a mano en el PC, porque si mañana cambias el DNS o el gateway, el PC se entera en la siguiente renovación.

dnsmasq no relee el fichero principal con una señal, así que hay que reiniciarlo:

```bash
sudo kill "$(cat /tmp/lab-dhcp/dnsmasq-servidor.pid)"
sudo ip netns exec srv1 dnsmasq --test --conf-file=config/dnsmasq-servidor.conf
sudo ip netns exec srv1 dnsmasq --conf-file=config/dnsmasq-servidor.conf
```

Y en el PC, soltar la IP y pedirla de nuevo:

```bash
sudo ip netns exec pc1 dhclient -r -v -cf config/dhclient-pc1.conf \
    -pf /tmp/lab-dhcp/dhclient-pc1.pid -lf /tmp/lab-dhcp/dhclient-pc1.leases eth0
sudo ip netns exec pc1 dhclient -v -cf config/dhclient-pc1.conf \
    -pf /tmp/lab-dhcp/dhclient-pc1.pid -lf /tmp/lab-dhcp/dhclient-pc1.leases eth0
```

```
DHCPRELEASE of 192.168.10.197 on eth0 to 192.168.20.10 port 67 (xid=0x355a2d1d)
DHCPDISCOVER on eth0 to 255.255.255.255 port 67 interval 3 (xid=0x1d2d5a35)
DHCPOFFER of 192.168.10.20 from 192.168.10.1
DHCPREQUEST for 192.168.10.20 on eth0 to 255.255.255.255 port 67 (xid=0x355a2d1d)
DHCPACK of 192.168.10.20 from 192.168.10.1 (xid=0x1d2d5a35)
bound to 192.168.10.20 -- renewal in 32456 seconds.
```

Mira a dónde va el RELEASE: `to 192.168.20.10`, directamente al servidor y no por broadcast. El PC ya tiene IP y sabe quién es el servidor (la opción 54, Server-ID), así que le habla en unicast y el router lo enruta como cualquier otro paquete, sin pasar por el relay. Las renovaciones de T1 funcionan igual. Esto tiene consecuencias cuando hay un firewall de por medio (pregunta 5 del escenario).

Y el DNS se ha actualizado solo:

```bash
cat /tmp/lab-dhcp/dnsmasq.leases
sudo ip netns exec pc1 dig +short pc-contabilidad.lan.example.com
sudo ip netns exec pc1 dig +noall +comments pc1.lan.example.com | grep status
```

```
1797604278 02:00:00:aa:10:01 192.168.10.20 pc-contabilidad *
1797521456 02:00:00:aa:30:01 192.168.30.233 * *
192.168.10.20
;; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 40647
```

`pc1` ya no existe en el DNS: el nombre de la reserva manda.

## Paso 10. Averías típicas

Dos fallos que vas a ver en la vida real, provocados para que reconozcas el síntoma.

**El relay no está.** Para el dnsmasq del router y pide IP desde `pc1` (suéltala antes con `dhclient -r` como en el paso 9):

```bash
sudo kill "$(cat /tmp/lab-dhcp/dnsmasq-relay.pid)"
sudo ip netns exec pc1 timeout 12 dhclient -d -v -cf config/dhclient-pc1.conf \
    -pf /tmp/lab-dhcp/dhclient-pc1.pid -lf /tmp/lab-dhcp/dhclient-pc1.leases eth0
```

```
DHCPDISCOVER on eth0 to 255.255.255.255 port 67 interval 3 (xid=0x91f651a)
DHCPDISCOVER on eth0 to 255.255.255.255 port 67 interval 4 (xid=0x91f651a)
DHCPDISCOVER on eth0 to 255.255.255.255 port 67 interval 4 (xid=0x91f651a)
DHCPDISCOVER on eth0 to 255.255.255.255 port 67 interval 7 (xid=0x91f651a)
```

DISCOVER tras DISCOVER, con intervalos cada vez más largos, y nada en el log del servidor. En un Windows esto acaba en una IP `169.254.x.x` (APIPA), que es la forma que tiene el sistema de decir "no me ha contestado nadie". Diagnóstico: captura en la pata del servidor (`lan-srv`). Si ahí no aparece nada, el problema está en el relay o antes; si aparece, está en el servidor.

Vuelve a arrancar el relay antes de seguir.

**Falta el rango de una red.** Comenta la línea `dhcp-range=set:invitados,...` del servidor, reinícialo y pide IP desde `inv1`. El cliente se comporta igual que antes (DISCOVER sin respuesta), pero esta vez el log del servidor lo dice claro:

```
dnsmasq-dhcp[1595]: no address range available for DHCP request via 192.168.30.1
dnsmasq-dhcp[1595]: no address range available for DHCP request via 192.168.30.1
```

La petición llega, el relay funciona, pero no hay ningún rango que case con el giaddr `192.168.30.1`. Pasa mucho al dar de alta una red nueva: se configura el relay en el router y se olvida el ámbito en el servidor, o al revés. Deja la línea como estaba y reinicia el servidor.

## Retos

1. Pon un firewall en `r1` para que los invitados solo puedan salir a internet y no lleguen a `192.168.20.10` (ni a su DNS). Comprueba con `dig @192.168.20.10` desde `inv1` que ya no contesta. Después suelta y renueva la IP de `inv1` y mira el contador de la regla de descarte. ¿Qué paquete se está comiendo y qué hay que añadir?
2. Quita `dhcp-ignore-names=tag:invitados`, reinicia el servidor, renueva `inv1` y pregunta `dig @192.168.20.10 intranet` desde `pc1`. ¿Qué responde? Vuelve a poner la línea y reinicia: ¿desaparece el problema en el acto?
3. Añade una impresora con reserva en la `.30` de la oficina y un alias `impresora.lan.example.com`. Para probarla sin crear otro equipo, cambia temporalmente la MAC de `pc1` (`ip -n pc1 link set eth0 address ...`) y vuelve a pedir IP.
4. Mueve las reservas a un fichero aparte con `dhcp-hostsfile=` y comprueba que con `kill -HUP` dnsmasq lo relee sin reiniciarse. En una oficina donde se dan de alta equipos a menudo, es mucho más cómodo.
5. Haz el paso 5 con otro cliente DHCP (`dhcpcd` o `udhcpc` de busybox) y compara la captura: ¿pide las mismas opciones (55)?
6. Sin montarlo, piensa qué cambiaría con IPv6 en esta red: ¿quién tendría que mandar los anuncios de router (RA), el router o `srv1`? ¿Seguiría haciendo falta un relay? Es la pregunta de entrada a un lab de IPv6.

## Si algo no va

| Síntoma | Lo primero que miraría |
|---|---|
| `dnsmasq: failed to create listening socket ... Address already in use` | Ya hay otro dnsmasq en ese equipo. `sudo ip netns pids srv1` y mata el que sobre, o lanza `desmontar.sh` y empieza de nuevo. |
| `dnsmasq` arranca pero no hay log | Se va a segundo plano y escribe en `/tmp/lab-dhcp`. Si la carpeta no existe (has desmontado), no puede escribir: vuelve a lanzar `montar_red.sh`. |
| DISCOVER sin respuesta y el log del servidor vacío | Relay parado o mal configurado. Captura en `lan-srv`. |
| `no address range available for DHCP request via X` | Falta el `dhcp-range` de la red X, o la máscara del rango no casa con el giaddr. |
| El PC recibe como gateway `192.168.20.10` | Falta `dhcp-option=tag:...,option:router,...`: dnsmasq se ha anunciado a sí mismo. |
| `dig intranet` da NXDOMAIN pero `ping intranet` funciona | Normal: `dig` no usa `search`. Usa `dig +search` o el nombre completo. |
| `dhclient` dice `Error: ipv4: Address already assigned.` | Has vuelto a pedir IP sin soltar la anterior. Es inofensivo, pero usa `dhclient -r` antes para no acabar con dos clientes corriendo. |
| La reserva no se aplica | ¿Has reiniciado dnsmasq tras editar? ¿La MAC es la de verdad (`ip -n pc1 link show eth0`)? |

## Desmontar

```bash
sudo ./scripts/desmontar.sh
```

Para los dnsmasq y dhclient de cada equipo, borra los namespaces (con ellos se van los cables) y limpia `/tmp/lab-dhcp` y los `resolv.conf` de `/etc/netns`.
