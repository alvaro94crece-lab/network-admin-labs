# Solución: DHCP centralizado con relay y DNS interno

Respuestas a las preguntas del escenario y a los retos. Los resultados que aparecen son los que obtuve al probarlo; las IPs coinciden con las del README.

## Preguntas del escenario

### 1. ¿Por qué un PC no consigue IP si el servidor DHCP está en otra red?

Porque el cliente no tiene IP ni sabe quién es el servidor, así que pregunta por broadcast (`0.0.0.0 → 255.255.255.255`, UDP 67). Un broadcast no sale de su dominio de difusión: el router lo recibe en `lan-ofi` y no lo reenvía a ninguna otra red. Es justo lo que se ve en el paso 4: los DISCOVER llegan a la interfaz del router y el servidor no recibe nada.

Hay que configurar un agente de reenvío DHCP en el router, una línea por cada red con clientes. En el lab es `dhcp-relay=192.168.10.1,192.168.20.10` en dnsmasq; con ISC sería `dhcrelay`, en Cisco `ip helper-address 192.168.20.10` en la interfaz o subinterfaz de cada VLAN, y en un MikroTik un `/ip dhcp-relay`. La alternativa sería un servidor DHCP en cada red, que es justo lo que el escenario quiere evitar.

### 2. ¿Cómo sabe el servidor de qué rango dar la IP?

Por el campo **giaddr** (Gateway-IP en la captura). El relay escribe ahí su propia IP en la red del cliente (`192.168.10.1`) antes de reenviar. El servidor busca qué `dhcp-range` contiene esa dirección (`192.168.10.100-199`, máscara /24) y usa ese. En el log se ve como `available DHCP range: 192.168.10.100 -- 192.168.10.199` y `tags: oficina`.

El giaddr sirve también para la vuelta: el servidor manda la respuesta a esa IP, puerto 67, y el relay la entrega al cliente en su red. Si no hay ningún rango que case, el servidor lo dice con `no address range available for DHCP request via 192.168.30.1` (paso 10).

### 3. ¿Por qué el OFFER tarda unos 3 segundos?

Porque dnsmasq, antes de ofrecer una IP nueva, hace un ping a esa IP y espera a ver si contesta alguien. Si contestara, significaría que hay un equipo usándola sin concesión (alguien con IP fija puesta a mano, por ejemplo) y elegiría otra. Lo dice el manual en la opción `--no-ping`, que es la que lo desactiva. No tiene nada que ver con el relay: con el servidor en la misma red pasaría igual. En el REQUEST no hay espera porque la IP ya está comprobada.

### 4. ¿Qué pasaría si un invitado se llama `intranet` y no hubiera `dhcp-ignore-names`?

Lo probé quitando la línea:

```
$ cat /tmp/lab-dhcp/dnsmasq.leases
1797521467 02:00:00:aa:30:01 192.168.30.233 intranet *
1797546641 02:00:00:aa:10:01 192.168.10.197 pc1 *

$ sudo ip netns exec pc1 dig +short @192.168.20.10 intranet
192.168.30.233
$ sudo ip netns exec pc1 dig +short intranet.lan.example.com
srv1.lan.example.com.
192.168.20.10
$ sudo ip netns exec pc1 dig +short -x 192.168.30.233
intranet.
```

El nombre del invitado entra en el DNS interno, sin dominio porque el `domain=` no cubre la red 30. El nombre completo `intranet.lan.example.com` sigue apuntando a `srv1` (el CNAME de la configuración manda), pero `intranet` a secas ya responde con la IP del portátil del invitado. En este lab los PCs preguntan primero por `intranet.lan.example.com` gracias al `search`, así que aquí no se nota, pero cualquier cliente o programa que pregunte por el nombre corto sin añadir el dominio acabaría hablando con el portátil de la visita. Es una forma muy barata de suplantar un servicio interno, y el motivo de no dejar que los clientes de una red no confiable registren nombres.

### 5. ¿Por qué el DHCPRELEASE no pasa por el relay?

Porque el cliente ya tiene IP y conoce al servidor (opción 54, Server-ID `192.168.20.10`), así que le manda el RELEASE directamente en unicast. Lo mismo pasa con la renovación en T1. Para el router es tráfico normal que se enruta por la cadena `forward`, no algo que reciba el relay.

La consecuencia aparece en el reto 1: si pones un firewall que corta todo lo que va de invitados a servidores, los RELEASE y las renovaciones unicast se descartan. El cliente no se queda sin IP (al llegar a T2 vuelve a preguntar por broadcast y eso sí pasa por el relay), pero el servidor no se entera de las IPs que se liberan y las renovaciones se retrasan. Hay que permitir explícitamente UDP 67 hacia el servidor.

## Retos

### Reto 1. Firewall para invitados

Las peticiones que reenvía el relay las genera el propio router, así que van por la cadena `output` y no les afecta una regla en `forward`. Lo que sí hay que dejar pasar es el unicast de los clientes hacia el servidor (pregunta 5).

```
table inet filtro {
    chain forward {
        type filter hook forward priority filter; policy accept;

        # renovaciones y RELEASE de DHCP van directos al servidor
        iifname "lan-inv" ip daddr 192.168.20.10 udp dport 67 accept comment "renovaciones DHCP unicast"

        ct state established,related accept
        iifname "lan-inv" oifname "wan0" accept
        iifname "lan-inv" counter drop comment "invitados solo a internet"
    }
}
```

Se carga con `sudo ip netns exec r1 nft -f fichero.nft`. La política es `accept` para no romper el resto del lab; en el router real se integraría en el `firewall.nft` del lab de VLANs, que ya va con `policy drop`.

Lo que obtuve sin la primera regla:

```
$ sudo ip netns exec inv1 dig +time=2 +tries=1 @192.168.20.10 intranet.lan.example.com
;; communications error to 192.168.20.10#53: timed out
$ sudo ip netns exec inv1 dig +short www.example.com
203.0.113.80
(dhclient -r y dhclient de nuevo en inv1)
$ sudo ip netns exec r1 nft list chain inet filtro forward | grep counter
		iifname "lan-inv" counter packets 2 bytes 421 drop comment "invitados solo a internet"
```

Dos paquetes descartados: la consulta DNS al servidor interno (lo que queríamos) y el DHCPRELEASE de 341 bytes (lo que no). Con la regla de UDP 67 delante, el RELEASE llega y aparece en el log del servidor como `DHCPRELEASE(eth0) 192.168.30.233 02:00:00:aa:30:01`. La concesión nueva se obtiene en los dos casos, porque DISCOVER y REQUEST van por el relay.

### Reto 2. Quitar `dhcp-ignore-names`

El resultado está en la pregunta 4. La segunda parte tiene trampa: si vuelves a poner la línea y reinicias, `intranet` sigue apuntando al invitado:

```
$ sudo ip netns exec pc1 dig +short intranet @192.168.20.10
192.168.30.233
```

dnsmasq carga las concesiones guardadas en `dnsmasq.leases` al arrancar, con el nombre que tenían. El nombre no desaparece hasta que el cliente renueva (o la concesión caduca). Al hacer `dhclient -r` y pedir IP otra vez en `inv1`, la línea del fichero pasa a `192.168.30.233 * *` y la consulta ya no devuelve nada. En una red real, después de cambiar algo así hay que revisar el fichero de concesiones y limpiar a mano lo que sobre (con dnsmasq parado).

### Reto 3. Impresora

En `dnsmasq-servidor.conf`:

```
dhcp-host=02:00:00:aa:10:99,impresora-planta1,192.168.10.30,24h
cname=impresora.lan.example.com,impresora-planta1.lan.example.com
```

El nombre del equipo (`impresora-planta1`) y el alias que usa la gente (`impresora`) van separados por la misma razón que `srv1` e `intranet`: si cambias la impresora, solo se toca la reserva. Para probarlo, `sudo ip -n pc1 link set eth0 address 02:00:00:aa:10:99`, soltar y pedir IP. Acuérdate de devolverle a `pc1` su MAC (`02:00:00:aa:10:01`).

### Reto 4. Reservas en fichero aparte

En `dnsmasq-servidor.conf`:

```
dhcp-hostsfile=/tmp/lab-dhcp/reservas.txt
```

Y en el fichero, una reserva por línea con el mismo formato que `dhcp-host` pero sin el `dhcp-host=`:

```
02:00:00:aa:10:01,pc-contabilidad,192.168.10.20,24h
```

Al añadir una línea, `kill -HUP` al dnsmasq basta. En el log aparece `read /tmp/lab-dhcp/reservas.txt` y, tras soltar y pedir IP, `pc1` recibe la `.20` sin haber reiniciado el servicio. Ojo: el HUP relee este fichero, `/etc/hosts` y similares, pero no el `.conf` principal.

### Reto 5. Otro cliente DHCP

No lo probé aquí, así que no pongo salida. Lo interesante de la comparación es la opción 55 (qué parámetros pide cada cliente) y la 12 (si manda nombre de host o no). Con `udhcpc` el nombre hay que pasarlo a mano (`-x hostname:pc1`); si no lo mandas, el equipo recibe IP igual pero no aparece en el DNS interno. Sirve para ver que el registro en DNS depende de lo que decida mandar el cliente.

### Reto 6. IPv6

Es una pregunta para pensar, no para montar. En IPv6 los anuncios de router (RA) los manda el router de cada red: son mensajes ICMPv6 de enlace local y no se reenvían, así que `srv1` no podría mandarlos a la oficina aunque quisiera. Con SLAAC el equipo se monta su dirección a partir del prefijo del RA y ni siquiera hace falta servidor DHCP. Si se quiere DHCPv6 centralizado (para repartir DNS o llevar control de direcciones), sigue haciendo falta un relay en el router, pero es otro protocolo distinto: usa multicast (`ff02::1:2`) y puertos UDP 546/547 en lugar de broadcast y 67/68.
