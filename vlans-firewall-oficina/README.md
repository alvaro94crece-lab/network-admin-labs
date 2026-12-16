# Segmentar la red de una oficina con VLANs y un firewall entre zonas

Lab de diseño de red montado entero en un solo Linux, sin switches ni routers físicos. Cada "equipo" es un *network namespace* y cada "cable" es un par `veth`. Con eso se monta un switch con VLANs, un router que enruta entre ellas (router-on-a-stick), un firewall con nftables que decide quién habla con quién y NAT para salir a internet.

Al acabar deberías saber explicar, y montar tú, qué es un puerto de acceso y uno troncal, por qué separar en VLANs no protege nada sin un firewall y cómo se traduce una tabla de "quién puede acceder a qué" a reglas concretas.

Nivel: intermedio. Hace falta manejarse con la terminal y tener claro qué es una IP, una máscara y un gateway.

## El escenario

Una oficina pequeña: 8 puestos, un servidor con la intranet y la base de datos, y wifi para clientes y visitas. Ahora mismo todo está en la misma red plana, `192.168.1.0/24`. Eso quiere decir que el portátil de cualquier visita que se conecte al wifi ve la base de datos igual que la ve un empleado.

Te piden rediseñarlo para que:

- los puestos de trabajo puedan usar la intranet, pero **no** conectarse directamente a la base de datos,
- el wifi de invitados tenga internet y **nada más**,
- desde los servidores no se pueda iniciar una conexión hacia los puestos (si un servidor cae, que no sirva de trampolín),
- el router solo se pueda administrar desde la red de oficina.

## El diseño

| VLAN | Nombre | Red | Gateway | Quién hay |
|---|---|---|---|---|
| 10 | OFICINA | 192.168.10.0/24 | .1 | `pc1` (.11), `pc2` (.12) |
| 20 | SERVIDORES | 192.168.20.0/24 | .1 | `srv1` (.10): intranet en el 80, "BD" en el 3306 |
| 30 | INVITADOS | 192.168.30.0/24 | .1 | `inv1` (.50) |
| — | WAN | 203.0.113.0/24 | .1 | `r1` (.2) ↔ `inet` (.1), que hace de internet |

```
                        inet (203.0.113.1)
                          │
                          │ wan0 203.0.113.2
                     ┌────┴────┐
                     │   r1    │  eth0.10 / eth0.20 / eth0.30
                     └────┬────┘
                          │ eth0  (troncal: 10,20,30 etiquetadas)
                          │
                         p24
               ┌──────────┴──────────┐
               │      sw  (br0)      │
               └─┬──────┬──────┬───┬─┘
                p1     p2     p3   p4      (acceso)
                 │      │      │    │
               pc1    pc2   srv1  inv1
              VLAN10 VLAN10 VLAN20 VLAN30
```

Y la política, que es lo que luego se convierte en reglas:

| Desde \ Hacia | OFICINA | SERVIDORES | INVITADOS | Internet | Router |
|---|---|---|---|---|---|
| **OFICINA** | sí | web (80/443) y ping | no | sí | ssh y ping |
| **SERVIDORES** | no | sí | no | sí | ping |
| **INVITADOS** | no | no | sí | sí | ping |
| **Internet** | no | no | no | — | no |

Lo que no aparece como permitido, se bloquea. Es la idea de "denegar por defecto": se escribe lo que se quiere permitir y no lo que se quiere prohibir. Así, cuando alguien monte un servicio nuevo en un servidor, no quedará expuesto sin que nadie lo haya decidido.

## Requisitos

- Una máquina virtual con Debian 12 o Ubuntu 22.04/24.04. **No sirve un contenedor Docker normal** (no deja crear bridges ni namespaces). WSL2 debería funcionar, pero no lo he probado.
- Permisos de root.
- Paquetes:

```bash
sudo apt install iproute2 nftables tcpdump python3
```

Todo se queda dentro de namespaces, así que no toca la red de tu VM. Si algo se lía, `sudo ./scripts/desmontar.sh` lo borra todo.

En `scripts/` tienes `montar_red.sh`, que hace de golpe los pasos 2 a 6. La gracia del lab es hacerlo a mano la primera vez, pero viene bien para volver a un estado limpio rápidamente.

---

## Paso 1. Las piezas

Tres conceptos de Linux que vamos a usar como si fueran hardware:

- **Network namespace (`ip netns`)**: una pila de red aislada, con sus propias interfaces, IPs, rutas y firewall. Para lo que nos importa, es un equipo independiente. Los procesos que lances dentro con `ip netns exec <nombre> <comando>` solo ven la red de ese namespace.
- **Par veth**: dos interfaces unidas. Lo que entra por una sale por la otra. Es un cable: metes un extremo en un namespace y el otro en otro.
- **Bridge con `vlan_filtering`**: un switch de capa 2 que además entiende de VLANs. Es lo que hace de switch gestionable.

## Paso 2. Crear los equipos

```bash
for ns in sw r1 pc1 pc2 srv1 inv1 inet; do
    sudo ip netns add $ns
    sudo ip -n $ns link set lo up
done
ip netns list
```

`ip -n <ns>` es un atajo de `ip netns exec <ns> ip`. Levantamos `lo` en cada uno porque un namespace nuevo arranca con todo apagado, loopback incluido, y hay programas que fallan sin él.

## Paso 3. Tirar los cables

Cada equipo va conectado a un puerto del switch. Para `pc1`, por ejemplo:

```bash
sudo ip link add eth0-pc1 type veth peer name p1   # crear el cable
sudo ip link set eth0-pc1 netns pc1                 # un extremo al PC
sudo ip -n pc1 link set eth0-pc1 name eth0          # dentro del PC se llama eth0
sudo ip link set p1 netns sw                        # el otro extremo, al switch
```

**Por qué el baile de nombres:** los dos extremos se crean primero en el namespace principal, donde no puede haber dos interfaces que se llamen `eth0`. Por eso se crea con un nombre único, se mueve y luego se renombra dentro.

Repite lo mismo para el resto:

| Equipo | Interfaz en el equipo | Puerto del switch |
|---|---|---|
| pc1 | eth0 | p1 |
| pc2 | eth0 | p2 |
| srv1 | eth0 | p3 |
| inv1 | eth0 | p4 |
| r1 | eth0 | p24 |

Y el cable del router hacia "internet", que no pasa por el switch:

```bash
sudo ip link add wan0 type veth peer name eth0-inet
sudo ip link set wan0 netns r1
sudo ip link set eth0-inet netns inet
sudo ip -n inet link set eth0-inet name eth0
```

Comprueba que cada cosa está donde toca:

```bash
sudo ip -n sw link    # deberías ver p1, p2, p3, p4, p24
sudo ip -n r1 link    # eth0 y wan0
```

## Paso 4. El switch y sus VLANs

```bash
sudo ip -n sw link add br0 type bridge vlan_filtering 1
for p in p1 p2 p3 p4 p24; do
    sudo ip -n sw link set $p master br0
    sudo ip -n sw link set $p up
    sudo ip netns exec sw bridge vlan del dev $p vid 1
done
sudo ip -n sw link set br0 up
```

`vlan_filtering 1` es lo que convierte un bridge "tonto" en un switch con VLANs. Sin eso, el bridge reenvía todo a todos los puertos.

El `bridge vlan del ... vid 1` merece explicación: al meter un puerto en el bridge, Linux lo pone en la VLAN 1, igual que hace un switch Cisco de fábrica. Si no la quitamos, todos los puertos comparten la VLAN 1 y podrían verse entre ellos por ahí, que es justo lo que queremos evitar.

Ahora los **puertos de acceso**, los de los equipos finales:

```bash
sudo ip netns exec sw bridge vlan add dev p1 vid 10 pvid untagged
sudo ip netns exec sw bridge vlan add dev p2 vid 10 pvid untagged
sudo ip netns exec sw bridge vlan add dev p3 vid 20 pvid untagged
sudo ip netns exec sw bridge vlan add dev p4 vid 30 pvid untagged
```

- `pvid` (port VLAN ID): las tramas que **entran** por este puerto sin etiqueta se asignan a esta VLAN. Los PCs no saben nada de VLANs y mandan tramas normales, así que el switch es quien decide a qué VLAN pertenecen.
- `untagged`: al **salir** por este puerto, se le quita la etiqueta. El PC recibe una trama normal.

Y el **troncal** hacia el router, que lleva las tres VLANs a la vez por un solo cable:

```bash
for v in 10 20 30; do
    sudo ip netns exec sw bridge vlan add dev p24 vid $v
done
```

Aquí no ponemos `pvid` ni `untagged`, así que las tramas salen **con** la etiqueta 802.1Q. Es la única manera de que el router sepa de qué VLAN viene cada trama.

Para verlo todo:

```bash
sudo ip netns exec sw bridge vlan show
```

Debería salir algo así (el formato cambia un poco según la versión de iproute2):

```
port              vlan-id
p1                10 PVID Egress Untagged
p2                10 PVID Egress Untagged
p3                20 PVID Egress Untagged
p4                30 PVID Egress Untagged
p24               10
                  20
                  30
br0               1 PVID Egress Untagged
```

## Paso 5. IPs y primera prueba: las VLANs aíslan

```bash
sudo ip -n pc1  addr add 192.168.10.11/24 dev eth0
sudo ip -n pc2  addr add 192.168.10.12/24 dev eth0
sudo ip -n srv1 addr add 192.168.20.10/24 dev eth0
sudo ip -n inv1 addr add 192.168.30.50/24 dev eth0
for ns in pc1 pc2 srv1 inv1; do sudo ip -n $ns link set eth0 up; done

sudo ip -n pc1  route add default via 192.168.10.1
sudo ip -n pc2  route add default via 192.168.10.1
sudo ip -n srv1 route add default via 192.168.20.1
sudo ip -n inv1 route add default via 192.168.30.1
```

Prueba:

```bash
sudo ip netns exec pc1 ping -c2 192.168.10.12   # pc1 -> pc2, misma VLAN
sudo ip netns exec pc1 ping -c2 192.168.20.10   # pc1 -> srv1, otra VLAN
```

El primero funciona. El segundo da `Destination Host Unreachable`. Fíjate en **por qué**: `pc1` sabe que `192.168.20.10` no está en su red, así que intenta mandarlo a su gateway, `192.168.10.1`. Pregunta por ARP quién tiene esa IP y nadie contesta, porque todavía no hay router.

Ahora una prueba más interesante. Ponle a `inv1` una IP de la red de oficina, como haría alguien que intenta colarse:

```bash
sudo ip -n inv1 addr add 192.168.10.99/24 dev eth0
sudo ip netns exec inv1 ping -c2 192.168.10.11
sudo ip -n inv1 addr del 192.168.10.99/24 dev eth0   # y la quitamos
```

No llega. Aunque esté en la misma subred **IP**, está en otra VLAN, y el switch no deja pasar tramas de la VLAN 30 a la 10. La separación la hace el switch en capa 2, no la configuración del equipo, y por eso un usuario no se la puede saltar cambiándose la IP.

## Paso 6. El router: router-on-a-stick

Un solo cable (el troncal) y, encima, una **subinterfaz** por VLAN:

```bash
sudo ip -n r1 link set eth0 up
for v in 10 20 30; do
    sudo ip -n r1 link add link eth0 name eth0.$v type vlan id $v
    sudo ip -n r1 addr add 192.168.$v.1/24 dev eth0.$v
    sudo ip -n r1 link set eth0.$v up
done
```

`eth0.10` es una interfaz virtual que, al enviar, pone la etiqueta 10 en la trama y, al recibir, solo recoge las que llegan con la etiqueta 10. Para el router son tres interfaces distintas, cada una en su red, aunque físicamente vayan por el mismo cable.

La salida a internet y lo que convierte un Linux en router:

```bash
sudo ip -n r1 addr add 203.0.113.2/24 dev wan0
sudo ip -n r1 link set wan0 up
sudo ip -n r1 route add default via 203.0.113.1
sudo ip netns exec r1 sysctl -w net.ipv4.ip_forward=1
```

Sin `ip_forward=1`, Linux descarta cualquier paquete que no vaya dirigido a él. Es el interruptor que lo convierte en router.

"Internet" y los servicios de prueba:

```bash
sudo ip -n inet addr add 203.0.113.1/24 dev eth0
sudo ip -n inet link set eth0 up

mkdir -p /tmp/lab-vlans
sudo ip netns exec srv1 python3 -m http.server 80   -d /tmp/lab-vlans >/dev/null 2>&1 &
sudo ip netns exec srv1 python3 -m http.server 3306 -d /tmp/lab-vlans >/dev/null 2>&1 &
sudo ip netns exec inet python3 -m http.server 80   -d /tmp/lab-vlans >/dev/null 2>&1 &
sudo ip netns exec r1   python3 -m http.server 22   -d /tmp/lab-vlans >/dev/null 2>&1 &
```

El 3306 y el 22 no son un MySQL ni un SSH de verdad: es un servidor web escuchando en ese puerto. Para comprobar si el firewall deja llegar o no, nos basta con que haya algo escuchando.

Ahora lanza la batería de pruebas:

```bash
sudo ./scripts/probar_red.sh
```

El script prueba 14 combinaciones y compara con lo que debería pasar según la política. Verás muchos `<-- no coincide`, y es lo esperado. Hay dos cosas que mirar:

1. **Todo lo interno se ve con todo.** Los invitados llegan a la intranet, a la "BD" y al SSH del router. Hemos separado en VLANs, pero en cuanto el router enruta entre ellas, el aislamiento del paso 5 desaparece. **Las VLANs separan, el firewall protege.** Es un error muy habitual dar por hecho que con poner VLANs ya está.
2. **Nadie llega a internet.** El paquete sí sale: `inet` lo recibe desde `192.168.10.11`. Pero `inet` no tiene ni idea de dónde está la red `192.168.10.0/24` (no tiene ruta), así que la respuesta no vuelve. En internet real pasa lo mismo: las IPs privadas no se enrutan. Hace falta NAT.

## Paso 7. Ver las etiquetas con tcpdump

Antes de cerrar el grifo, conviene ver con tus propios ojos lo que es un troncal. En una terminal:

```bash
sudo ip netns exec sw tcpdump -e -n -i p24 icmp
```

En otra:

```bash
sudo ip netns exec pc1 ping -c2 192.168.20.10
```

`-e` muestra las cabeceras Ethernet. Verás algo como:

```
... ethertype 802.1Q (0x8100), length 102: vlan 10, p 0, ethertype IPv4, 192.168.10.11 > 192.168.20.10: ICMP echo request ...
... ethertype 802.1Q (0x8100), length 102: vlan 20, p 0, ethertype IPv4, 192.168.10.11 > 192.168.20.10: ICMP echo request ...
```

El mismo ping pasa **dos veces** por el troncal: sube al router por la VLAN 10 y el router lo devuelve al switch por la VLAN 20. Es la contrapartida del router-on-a-stick: todo el tráfico entre VLANs cruza ese cable dos veces. Para una oficina de este tamaño da igual, pero en redes grandes es la razón para usar switches de capa 3.

Ahora haz la misma captura en un puerto de acceso (`-i p1`). Ahí no hay `vlan 10`: el switch quita la etiqueta antes de entregarla al PC.

## Paso 8. El firewall

Abre `scripts/firewall.nft`, que está comentado. Lo importante es la cadena `forward`, la que decide qué pasa **a través** del router:

```
chain forward {
    type filter hook forward priority filter; policy drop;

    ct state established,related accept
    ct state invalid drop

    iifname $OFICINA oifname $SERVIDORES tcp dport { 80, 443 } accept
    iifname $OFICINA oifname $SERVIDORES icmp type echo-request accept

    iifname { $OFICINA, $SERVIDORES, $INVITADOS } oifname $WAN accept

    counter comment "descartado entre redes"
}
```

Línea a línea:

- **`policy drop`**: todo lo que no coincida con ninguna regla, fuera. Es la "denegación por defecto" del diseño.
- **`ct state established,related accept`**: esta línea es la clave de un firewall con estado. `ct` es el *connection tracking*: el kernel recuerda cada conexión que ha dejado pasar. Si `pc1` abre una conexión al puerto 80 de `srv1` y se permite, la respuesta de `srv1` es parte de una conexión `established` y pasa sola. Por eso no hace falta ninguna regla de "servidores → oficina", y por eso un servidor **no puede iniciar** una conexión hacia la oficina: esa sería `new` y no encaja en nada.
- **`ct state invalid drop`**: paquetes que no tienen sentido para ninguna conexión (un ACK sin SYN previo, por ejemplo). Típico de escaneos raros.
- **Las reglas de oficina → servidores** van por interfaz de entrada y de salida (`iifname`/`oifname`) en vez de por IP. Así, si mañana se añade un segundo servidor en la VLAN 20, ya está cubierto, y un equipo con la IP cambiada no consigue nada: la interfaz por la que entra la decide el switch, no el equipo.
- El **3306 no aparece**, así que la oficina no llega a la BD. Si la intranet necesita la BD, la usa desde dentro de su propia VLAN, sin pasar por el router.
- **`counter`** al final: cuenta lo que llega hasta ahí (es decir, lo que se va a descartar). Ayuda mucho para saber si el firewall está bloqueando algo.

La cadena `input` es lo mismo pero para el tráfico **dirigido al router**: ping de cualquiera, SSH solo desde la oficina.

Y la tabla `nat`:

```
oifname $WAN masquerade
```

Todo lo que sale por la WAN se cambia de IP de origen por la del router (`203.0.113.2`). Así `inet` contesta al router y el router, gracias otra vez al connection tracking, sabe a quién devolverle cada respuesta.

Cárgalo y vuelve a probar:

```bash
sudo ip netns exec r1 nft -f scripts/firewall.nft
sudo ./scripts/probar_red.sh
```

Ahora debería salir `todo cuadra con la politica`.

## Paso 9. Saber qué está bloqueando y por qué

Cuando alguien llama diciendo "no me funciona X", hay que poder demostrar si es el firewall o no. Dos herramientas:

**Contadores:**

```bash
sudo ip netns exec r1 nft list chain inet filtro forward
```

Mira el `counter packets N` de la última regla. Lanza una conexión que debería bloquearse (`inv1` → intranet) y vuelve a mirarlo: ha subido.

**Trazas**, que son mucho más finas: muestran por qué reglas pasa un paquete concreto y qué decisión se toma.

```bash
# marcar para trazar solo el tráfico de invitados
sudo ip netns exec r1 nft insert rule inet filtro forward ip saddr 192.168.30.0/24 meta nftrace set 1

# en una terminal, escuchar
sudo ip netns exec r1 nft monitor trace

# en otra, provocarlo
sudo ip netns exec inv1 timeout 2 bash -c 'exec 3<>/dev/tcp/192.168.20.10/80'
```

Saldrá algo así:

```
trace id 37d88b3e inet filtro forward packet: iif "eth0.30" oif "eth0.20" ... ip saddr 192.168.30.50 ip daddr 192.168.20.10 ... tcp dport 80 tcp flags == syn
trace id 37d88b3e inet filtro forward rule ip saddr 192.168.30.0/24 meta nftrace set 1 (verdict continue)
trace id 37d88b3e inet filtro forward rule counter packets 0 bytes 0 comment "descartado entre redes" (verdict continue)
trace id 37d88b3e inet filtro forward policy drop
```

Se lee de arriba abajo: entra por `eth0.30`, va hacia `eth0.20`, no encaja con ninguna regla de `accept`, llega al final y la política lo descarta. Cuando termines, quita la regla de traza (con `nft -a list chain ...` ves su `handle` y la borras con `nft delete rule inet filtro forward handle N`) o vuelve a cargar `firewall.nft`, que empieza con `flush ruleset`.

## Paso 10. Retos para seguir

Están ordenados de menos a más trabajo. Para cada uno, actualiza primero la tabla de política y después las reglas, y añade las pruebas correspondientes a `probar_red.sh`.

1. Añade una **impresora** en una VLAN 40 (`192.168.40.0/24`). La oficina debe poder imprimir (TCP 9100) y nadie más debe poder llegar a ella. Ojo: la impresora tampoco necesita salir a internet.
2. Los invitados no deberían poder hacer ping al gateway de la oficina (`192.168.10.1`), solo al suyo. Ahora mismo sí pueden. ¿Por qué? Pista: mira la cadena `input` y piensa qué IPs tiene el router.
3. Publica la intranet hacia internet en el puerto 8080 del router (**DNAT**), pero sin abrir nada más. Prueba desde `inet` con `curl http://203.0.113.2:8080`.
4. Haz que las reglas se apliquen por **conjuntos con nombre** (`set`) en vez de puertos escritos a mano, para que añadir un puerto nuevo sea una sola línea.

## Si algo no va

| Síntoma | Lo primero que miraría |
|---|---|
| `pc1` no llega ni a `pc2` | `bridge vlan show`: ¿p1 y p2 están en la 10 con `PVID`? ¿Los puertos y `br0` están `UP`? |
| Nada llega al router | ¿`p24` tiene las VLANs **sin** `untagged`? ¿`r1` tiene `eth0` levantado (no solo las `eth0.X`)? |
| Hay VLANs que se ven entre ellas sin router | Se te ha olvidado quitar la VLAN 1 de algún puerto. |
| Llega a otras VLANs pero no a internet | NAT: `nft list table ip nat`. ¿`ip_forward` está a 1? |
| `Error: Could not process rule` al cargar el `.nft` | Versión antigua de nftables. Prueba a quitar `priority filter` y poner `priority 0`. |
| Todo funciona pero el script dice que no coincide | ¿Están arrancados los `http.server`? `sudo ip netns pids srv1` |

## Desmontar

```bash
sudo ./scripts/desmontar.sh
```

Al borrar un namespace se borran sus interfaces y, con ellas, el otro extremo de cada cable, así que no queda nada colgando.
