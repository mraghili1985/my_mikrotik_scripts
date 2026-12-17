# =====================================================================
#  IKEv2 (EAP-RADIUS) server - automatic installer for MikroTik RouterOS v7
#
#  Usage (on the router):   /import file-name=ikev2-install.rsc verbose=no
#  Or from Windows:         .\deploy.ps1 -Router <ip> -Domain <fqdn>
#  Or straight from GitHub: see README (":global ikev2Domain", fetch, import)
#
#  Safe to re-run: it first removes the objects it created before
#  (names ikev2-*, firewall comments starting with "ikev2").
#  It refuses to run when another IKEv2 server (any-address peer) is
#  already on the router, unless force is true: then it disables that
#  identity. Site-to-site and IKEv1/L2TP setups are left alone.
# =====================================================================
{
# ------------------------- SETTINGS ----------------------------------
# Router's public domain. It must resolve to this router, and TCP 80
# must reach the router from the internet (Let's Encrypt check).
:local domain "vpn.example.com"
# Client address network and pool range (must be inside poolNet).
# "auto": keep the network of an earlier install, or else take the first
# free /22 from 10.66.0.0/22 .. 10.99.0.0/22 (not used by an address,
# route, NAT rule or IP pool). Or set both, e.g.
#   :local poolNet 10.66.0.0/22
#   :local poolRange "10.66.0.10-10.66.3.250"
:local poolNet "auto"
:local poolRange ""
# DNS pushed to clients.
:local dnsServers "8.8.8.8,1.1.1.1"
# TCP MSS for traffic inside the tunnel.
:local mss 1360
# RADIUS (panel). Leave radiusAddr empty to only add "ipsec" to the
# services of the /radius entries that already exist.
:local radiusAddr ""
:local radiusSecret ""
# RADIUS accounting interim update for IPsec users (old doc: 00:00:20).
:local radiusInterim "20s"
# Clock and NTP (Iran).
:local setClock true
:local timeZone "Asia/Tehran"
:local ntpServers {"ir.pool.ntp.org";"0.asia.pool.ntp.org";"time.day.ir"}
# Keep TCP 80 open after install (needed for automatic certificate renewal).
:local keepPort80 true
# Seconds to wait for the certificate.
:local acmeTimeout 180
# Let's Encrypt chain sent to clients with the server certificate.
:local chainUrls {"yr1"="https://letsencrypt.org/certs/gen-y/int-yr1.pem";"yr2"="https://letsencrypt.org/certs/gen-y/int-yr2.pem";"rootyr"="https://letsencrypt.org/certs/gen-y/root-yr-by-x1.pem";"isrgx1"="https://letsencrypt.org/certs/isrgrootx1.pem"}
# Disable another IKEv2 server's identity instead of stopping.
:local force false
# ---------------------------------------------------------------------

# Overrides from global variables, so the file can be fetched and run
# without editing it. Example:
#   :global ikev2Domain "vpn1.example.com"
#   :global ikev2PoolNet "10.67.0.0/22"; :global ikev2PoolRange "10.67.0.10-10.67.3.250"
#   :global ikev2Dns "8.8.8.8,1.1.1.1"
#   :global ikev2RadiusAddr "1.2.3.4"; :global ikev2RadiusSecret "secret"
#   :global ikev2Force true
#   :global ikev2Interim "20s"
:global ikev2Domain
:global ikev2PoolNet
:global ikev2PoolRange
:global ikev2Dns
:global ikev2RadiusAddr
:global ikev2RadiusSecret
:global ikev2Force
:global ikev2Interim
:if ([:len $ikev2Interim] > 0) do={ :set radiusInterim $ikev2Interim }
:if ([:len $ikev2Domain] > 0) do={ :set domain $ikev2Domain }
:if ([:len $ikev2PoolNet] > 0) do={ :set poolNet $ikev2PoolNet }
:if ([:len $ikev2PoolRange] > 0) do={ :set poolRange $ikev2PoolRange }
:if ([:len $ikev2Dns] > 0) do={ :set dnsServers $ikev2Dns }
:if ([:len $ikev2RadiusAddr] > 0) do={ :set radiusAddr $ikev2RadiusAddr }
:if ([:len $ikev2RadiusSecret] > 0) do={ :set radiusSecret $ikev2RadiusSecret }
:if ($ikev2Force = true || $ikev2Force = "yes") do={ :set force true }

:local say do={ :put ("[ikev2] " . $1); :log info ("ikev2-install: " . $1) }

# ===== 1. Pre-flight checks =====
$say "checking prerequisites"
:local ver [/system resource get version]
:if ([:pick $ver 0 1] != "7") do={ :error ("RouterOS v7 is required, this router runs " . $ver) }
:if ($domain = "vpn.example.com" || [:len $domain] = 0) do={ :error "Set the domain setting at the top of the script first" }

# Other IPsec setups are left alone. Only another IKEv2 server that
# answers any address (like ours) clashes: the router could pick its
# identity instead of ours. Site-to-site peers and IKEv1/L2TP are fine.
:local clash [:toarray ""]
:foreach i in=[/ip ipsec identity find where peer!="ikev2-peer" dynamic=no disabled=no] do={
  :local pn [:tostr [/ip ipsec identity get $i peer]]
  :local p [/ip ipsec peer find where name=$pn disabled=no]
  :if ([:len $p] > 0) do={
    :local em [:tostr [/ip ipsec peer get [:pick $p 0] exchange-mode]]
    :local ad [:tostr [/ip ipsec peer get [:pick $p 0] address]]
    :if ($em = "ike2" && ($ad = "" || $ad = "0.0.0.0/0" || $ad = "::/0")) do={
      :set clash ($clash, $i)
    } else={
      $say ("leaving IPsec peer " . $pn . " alone (" . $em . ", " . $ad . ")")
    }
  }
}
:if ([:len $clash] > 0) do={
  :local names ""
  :foreach i in=$clash do={ :set names ($names . " " . [:tostr [/ip ipsec identity get $i peer]]) }
  :if (!$force) do={ :error ("Another IKEv2 server is already on this router (peer" . $names . "). Remove or disable it, or set force to true to disable it automatically.") }
}

:local resolved ""
:do { :set resolved [:resolve $domain] } on-error={ :error ("DNS: cannot resolve " . $domain) }
:local onRouter false
:foreach a in=[/ip address find] do={
  :local ad [/ip address get $a address]
  :if ([:pick $ad 0 [:find $ad "/"]] = [:tostr $resolved]) do={ :set onRouter true }
}

# Returns what already uses network $net (empty when it is free).
# Our own pool and our own NAT rule do not count.
:local conflict do={
  :local netIp [:toip [:pick [:tostr $net] 0 [:find [:tostr $net] "/"]]]
  :foreach a in=[/ip address find] do={
    :local ad [/ip address get $a address]
    :local ap [[:parse (":return " . [/ip address get $a network] . [:pick $ad [:find $ad "/"] [:len $ad]])]]
    :if (([:toip [:pick $ad 0 [:find $ad "/"]]] in $net) || ($netIp in $ap)) do={ :return ("router address " . $ad) }
  }
  :foreach r in=[/ip route find where dynamic=no] do={
    :local dst [/ip route get $r dst-address]
    :if ([:typeof $dst] = "ip-prefix" && $dst != 0.0.0.0/0) do={
      :local d [:toip [:pick [:tostr $dst] 0 [:find [:tostr $dst] "/"]]]
      :if (($d in $net) || ($netIp in $dst)) do={ :return ("route " . [:tostr $dst]) }
    }
  }
  :foreach n in=[/ip firewall nat find] do={
    :local s [:tostr [/ip firewall nat get $n src-address]]
    :local cm [:tostr [/ip firewall nat get $n comment]]
    # a catch-all rule (10.0.0.0/8, 172.16.0.0/12) only NATs the new pool too: not a conflict
    :if ([:pick $cm 0 5] != "ikev2" && [:len $s] > 0 && [:pick $s 0 1] != "!" && [:typeof [:find $s "/"]] = "num" && [:tonum [:pick $s ([:find $s "/"] + 1) [:len $s]]] >= 16) do={
      :local sp [[:parse (":return " . $s)]]
      :if (([:toip [:pick $s 0 [:find $s "/"]]] in $net) || ($netIp in $sp)) do={ :return ("NAT rule for " . $s) }
    }
  }
  :foreach p in=[/ip pool find where name!="ikev2-pool"] do={
    :foreach rg in=[/ip pool get $p ranges] do={
      :local hit false
      :if ([:typeof [:find $rg "/"]] = "num") do={
        :local rp [[:parse (":return " . $rg)]]
        :if (([:toip [:pick $rg 0 [:find $rg "/"]]] in $net) || ($netIp in $rp)) do={ :set hit true }
      } else={
        :local a $rg
        :local b $rg
        :local dash [:find $rg "-"]
        :if ([:typeof $dash] = "num") do={ :set a [:pick $rg 0 $dash]; :set b [:pick $rg ($dash + 1) [:len $rg]] }
        :if (([:toip $a] in $net) || ([:toip $b] in $net) || ($netIp >= [:toip $a] && $netIp <= [:toip $b])) do={ :set hit true }
      }
      :if ($hit) do={ :return ("IP pool " . [/ip pool get $p name] . " (" . $rg . ")") }
    }
  }
  :return ""
}

:if ([:tostr $poolNet] = "auto") do={
  :local found false
  :local tpl [/ip ipsec policy find where group="ikev2-group" template=yes]
  :local pl [/ip pool find where name="ikev2-pool"]
  :if ([:len $tpl] > 0 && [:len $pl] > 0) do={
    :local c [/ip ipsec policy get [:pick $tpl 0] dst-address]
    :local rr [/ip pool get [:pick $pl 0] ranges]
    :if ([:typeof $rr] = "array") do={ :set rr ($rr->0) }
    :local why [$conflict net=$c]
    :if ([:len $why] = 0) do={
      :set poolNet $c
      :set poolRange [:tostr $rr]
      :set found true
      $say "keeping the client network of the earlier install"
    } else={
      $say ("the earlier client network " . [:tostr $c] . " now overlaps " . $why . ", picking a new one")
    }
  }
  :for i from=66 to=99 do={
    :if (!$found) do={
      :local c [[:parse (":return 10." . $i . ".0.0/22")]]
      :local why [$conflict net=$c]
      :if ([:len $why] = 0) do={
        :set poolNet $c
        :set poolRange ("10." . $i . ".0.10-10." . $i . ".3.250")
        :set found true
      } else={
        $say ("10." . $i . ".0.0/22 is in use (" . $why . "), trying the next one")
      }
    }
  }
  :if (!$found) do={ :error "No free /22 from 10.66.0.0 to 10.99.0.0. Set poolNet and poolRange by hand." }
} else={
  :if ([:typeof $poolNet] = "str") do={ :do { :set poolNet [[:parse (":return " . $poolNet)]] } on-error={} }
  :if ([:typeof $poolNet] != "ip-prefix") do={ :error ("poolNet is not a network like 10.67.0.0/22: " . [:tostr $poolNet]) }
  :if ([:len $poolRange] = 0) do={ :error "Set poolRange together with poolNet" }
  :local why [$conflict net=$poolNet]
  :if ([:len $why] > 0) do={ :error ("Pool " . [:tostr $poolNet] . " overlaps " . $why . ". Choose another poolNet, or leave it on auto.") }
}
$say ("client network " . [:tostr $poolNet] . ", pool " . $poolRange)

:if ($onRouter) do={
  $say ($domain . " -> " . $resolved . " (on this router)")
} else={
  $say ("WARNING: " . $domain . " -> " . $resolved . " is not a local address (fine only if the router is behind 1:1 NAT)")
}

# ===== 2. Clock and NTP =====
:if ($setClock) do={
  $say ("clock: " . $timeZone . " + NTP")
  /system clock set time-zone-autodetect=no time-zone-name=$timeZone
  /system ntp client set enabled=yes
  :do {
    :foreach s in=$ntpServers do={
      :if ([:len [/system ntp client servers find address=$s]] = 0) do={ /system ntp client servers add address=$s }
    }
  } on-error={
    :local list ""
    :foreach s in=$ntpServers do={ :if ([:len $list] > 0) do={ :set list ($list . ",") }; :set list ($list . $s) }
    /system ntp client set servers=$list
  }
}

# ===== 3. Remove a previous install =====
$say "removing objects from a previous install (if any)"
/ip ipsec identity remove [find peer="ikev2-peer"]
:foreach i in=$clash do={
  /ip ipsec identity set $i disabled=yes
  $say ("disabled the other IKEv2 identity (peer " . [:tostr [/ip ipsec identity get $i peer]] . "), enable it again to undo")
}
/ip ipsec policy remove [find group="ikev2-group" template=yes]
/ip ipsec peer remove [find name="ikev2-peer"]
/ip ipsec profile remove [find name="ikev2-profile"]
/ip ipsec policy group remove [find name="ikev2-group"]
/ip ipsec proposal remove [find name="ikev2-proposal"]
/ip ipsec mode-config remove [find name="ikev2-cfg"]
/ip pool remove [find name="ikev2-pool"]
/ip firewall filter remove [find comment~"^ikev2"]
/ip firewall nat remove [find comment~"^ikev2"]
/ip firewall mangle remove [find comment~"^ikev2"]

# Remember the first existing rule of each table, so ours can go above it.
:local firstFilter [:pick [/ip firewall filter find where dynamic=no] 0]
:local firstNat [:pick [/ip firewall nat find where dynamic=no] 0]
:local firstMangle [:pick [/ip firewall mangle find where dynamic=no] 0]

# ===== 4. Server certificate (Let's Encrypt) =====
:local needCert true
:local certId [/certificate find name="ikev2-server"]
:if ([:len $certId] > 0) do={
  :local cn [/certificate get $certId common-name]
  :local pk [/certificate get $certId private-key]
  :if ($cn = $domain && $pk) do={
    :set needCert false
    $say "certificate ikev2-server already exists, keeping it"
  } else={
    $say ("certificate ikev2-server is for " . $cn . ", replacing it")
    /certificate remove $certId
  }
}

/ip firewall filter add chain=input action=accept protocol=tcp dst-port=80 comment="ikev2-acme"
:if ([:len $firstFilter] > 0) do={ /ip firewall filter move [find comment="ikev2-acme"] destination=$firstFilter }

# The www address limit is "available-from" on RouterOS 7.24+ and
# "address" before. Commands that set it are built with :parse, so an
# older RouterOS does not reject the whole script when loading it.
:local wwwProp "available-from"
:do { :local x [/ip service get [find name="www"] available-from] } on-error={ :set wwwProp "address" }
:local wwwSet do={
  :local v "\"\""
  :if ([:len $acl] > 0) do={ :set v $acl }
  [[:parse ("/ip service set [find name=\"www\"] " . $prop . "=" . $v)]]
}

# Current www address limit as "a,b". If the renewal helper opened www,
# take the limit it saved.
:local wwwAcl ""
:do { :foreach a in=[/ip service get [find name="www"] $wwwProp] do={ :if ([:len $wwwAcl] > 0) do={ :set wwwAcl ($wwwAcl . ",") }; :set wwwAcl ($wwwAcl . $a) } } on-error={}
:if ([:len $wwwAcl] = 0) do={ :do { :set wwwAcl [/system script get [find name="ikev2-acme-www"] comment] } on-error={} }

# Port 80 forwarded somewhere else (for example a container that gets its own
# Let's Encrypt certificate): dst-nat wins over the router's www, so those
# rules are paused while this certificate is issued or renewed. The renewal
# helper keeps their ids and its state in its comment: "ids;no", "ids;<date
# it paused them>" or "ids;skip" (gave up after 2 days, rules back on).
:local natIds ""
:local natState "no"
:do {
  :local c [/system script get [find name="ikev2-acme-nat"] comment]
  :local s [:find $c ";"]
  :set natIds [:pick $c 0 $s]
  :set natState [:pick $c ($s + 1) [:len $c]]
} on-error={}
:if ([:len $natIds] = 0) do={
  :foreach r in=[/ip firewall nat find where chain="dstnat" protocol="tcp" dst-port="80" !disabled !dynamic] do={
    :if ([:len $natIds] > 0) do={ :set natIds ($natIds . ",") }
    :set natIds ($natIds . $r)
  }
}

:if ($needCert) do={
  :if ([/ip service get [find name="www"] port] != 80) do={ :error "Service www must be on port 80 for Let's Encrypt" }
  /ip service set [find name="www"] disabled=no
  :if ([:len $wwwAcl] > 0) do={
    $say ("lifting the www limit (" . $wwwAcl . ") while the certificate is issued")
    $wwwSet prop=$wwwProp acl=""
  }
  :if ([:len $natIds] > 0) do={
    $say ("pausing the port 80 forwarding (" . $natIds . ") while the certificate is issued")
    :foreach i in=[:toarray $natIds] do={ :do { /ip firewall nat disable [:toid $i] } on-error={} }
  }
  $say ("requesting certificate for " . $domain)
  :local done false
  :local st "add-acme failed, upgrade RouterOS to the latest stable v7"
  :do {
    /certificate add-acme name=ikev2-server domain-names=$domain
    :set st ""
    :local waited 0
    :while (!$done && $waited < $acmeTimeout) do={
      :delay 5s
      :set waited ($waited + 5)
      :do { :set st [/certificate get [find name="ikev2-server"] acme-status] } on-error={}
      :if ([:typeof [:find $st "next update"]] = "num") do={ :set done true }
      :if ([:typeof [:find $st "fail"]] = "num" || [:typeof [:find $st "error"]] = "num") do={ :set waited $acmeTimeout }
    }
  } on-error={}
  :if ([:len $wwwAcl] > 0) do={ $wwwSet prop=$wwwProp acl=$wwwAcl }
  :if ([:len $natIds] > 0) do={
    :foreach i in=[:toarray $natIds] do={ :do { /ip firewall nat enable [:toid $i] } on-error={} }
    :set natState "no"
    $say "port 80 forwarding back on"
  }
  :if (!$done) do={ :error ("Certificate not ready: " . $st . ". Check DNS and TCP 80, then run again.") }
  $say ("certificate ready: " . $st)
}

# Renewal helper: when www is limited to some addresses, Let's Encrypt
# cannot renew. Every hour this opens www from the renewal day until the
# certificate is renewed, then puts the limit back.
/system scheduler remove [find name="ikev2-acme-www"]
/system script remove [find name="ikev2-acme-www"]
:if ([:len $wwwAcl] > 0 && $keepPort80) do={
  /system script add name=ikev2-acme-www comment=$wwwAcl policy=read,write,policy,test source=(":local acl [/system script get [find name=\"ikev2-acme-www\"] comment]; :local st \"\"; :do { :set st [/certificate get [find name=\"ikev2-server\"] acme-status] } on-error={}; :local open true; :local p [:find \$st \"next update at \"]; :if ([:typeof \$p] = \"num\") do={ :local d [:pick \$st (\$p + 15) (\$p + 25)]; :local t [/system clock get date]; :if ([:tonum ([:pick \$t 0 4] . [:pick \$t 5 7] . [:pick \$t 8 10])] < [:tonum ([:pick \$d 0 4] . [:pick \$d 5 7] . [:pick \$d 8 10])]) do={ :set open false } }; :local cur [/ip service get [find name=\"www\"] " . $wwwProp . "]; :if (\$open) do={ :if ([:len \$cur] > 0) do={ /ip service set [find name=\"www\"] " . $wwwProp . "=\"\"; :log warning (\"ikev2: www opened for certificate renewal: \" . \$st) } } else={ :if ([:len \$cur] = 0) do={ /ip service set [find name=\"www\"] " . $wwwProp . "=\$acl; :log info \"ikev2: www limit restored\" } }")
  /system scheduler add name=ikev2-acme-www interval=1h on-event=ikev2-acme-www policy=read,write,policy,test comment="ikev2 certificate renewal"
  $say ("renewal helper installed (www limit " . $wwwAcl . ")")
}

# Renewal helper for forwarded port 80: from the renewal day until the
# certificate is renewed the forwarding is paused; after 2 days without a
# renewal it is put back and left alone until the certificate renews.
/system scheduler remove [find name="ikev2-acme-nat"]
/system script remove [find name="ikev2-acme-nat"]
:if ([:len $natIds] > 0 && $keepPort80) do={
  /system script add name=ikev2-acme-nat comment=($natIds . ";" . $natState) policy=read,write,policy,test source=":local me [/system script find name=\"ikev2-acme-nat\"]; :local c [/system script get \$me comment]; :local s [:find \$c \";\"]; :local ids [:toarray [:pick \$c 0 \$s]]; :local state [:pick \$c (\$s + 1) [:len \$c]]; :local t [/system clock get date]; :local today [:tonum ([:pick \$t 0 4] . [:pick \$t 5 7] . [:pick \$t 8 10])]; :local st \"\"; :do { :set st [/certificate get [find name=\"ikev2-server\"] acme-status] } on-error={}; :local open true; :local p [:find \$st \"next update at \"]; :if ([:typeof \$p] = \"num\") do={ :local d [:pick \$st (\$p + 15) (\$p + 25)]; :if (\$today < [:tonum ([:pick \$d 0 4] . [:pick \$d 5 7] . [:pick \$d 8 10])]) do={ :set open false } }; :if (\$open && \$state = \"no\") do={ :foreach i in=\$ids do={ :do { /ip firewall nat disable [:toid \$i] } on-error={} }; /system script set \$me comment=([:pick \$c 0 \$s] . \";\" . \$today); :log warning (\"ikev2: port 80 forwarding paused for certificate renewal: \" . \$st) } else={ :if (\$open && \$state != \"skip\" && (\$today - [:tonum \$state]) >= 2) do={ :foreach i in=\$ids do={ :do { /ip firewall nat enable [:toid \$i] } on-error={} }; /system script set \$me comment=([:pick \$c 0 \$s] . \";skip\"); :log error (\"ikev2: certificate not renewed in 2 days, port 80 forwarding back on: \" . \$st) } }; :if (!\$open && \$state != \"no\") do={ :if (\$state != \"skip\") do={ :foreach i in=\$ids do={ :do { /ip firewall nat enable [:toid \$i] } on-error={} } }; /system script set \$me comment=([:pick \$c 0 \$s] . \";no\"); :log info \"ikev2: port 80 forwarding back on\" }"
  /system scheduler add name=ikev2-acme-nat interval=1h on-event=ikev2-acme-nat policy=read,write,policy,test comment="ikev2 certificate renewal"
  $say ("renewal helper installed (port 80 forwarding " . $natIds . ")")
}

$say "importing Let's Encrypt chain"
:foreach n,u in=$chainUrls do={
  :if ([:len [/certificate find name=$n]] = 0) do={
    :local f ("ikev2-" . $n . ".pem")
    /tool fetch url=$u dst-path=$f
    :delay 1s
    /certificate import file-name=$f passphrase="" name=$n
    :do { /file remove [find name=$f] } on-error={}
  }
}

# ===== 5. IPsec =====
$say "configuring IPsec"
/ip pool add name=ikev2-pool ranges=$poolRange

/ip ipsec mode-config add name=ikev2-cfg responder=yes address-pool=ikev2-pool address-prefix-length=32 static-dns=$dnsServers system-dns=no split-include=0.0.0.0/0

# sha1 is for Windows default settings
/ip ipsec proposal add name=ikev2-proposal auth-algorithms=sha256,sha1 enc-algorithms=aes-256-cbc,aes-128-cbc pfs-group=none

/ip ipsec policy group add name=ikev2-group
/ip ipsec policy add group=ikev2-group proposal=ikev2-proposal src-address=0.0.0.0/0 dst-address=$poolNet template=yes

# modp1024 is for Windows default settings
/ip ipsec profile add name=ikev2-profile hash-algorithm=sha256 enc-algorithm=aes-256,aes-128 dh-group=modp2048,ecp256,modp1024 nat-traversal=yes

# no local-address on purpose
/ip ipsec peer add name=ikev2-peer exchange-mode=ike2 profile=ikev2-profile passive=yes

# remote-id=ignore: Windows sends its local IP and Android the username as ID
# my-id=auto: with my-id=fqdn Windows gets "identity not found" (tested on RouterOS 7.24)
# isrgx1: root that Windows trusts, so it can match the chain
/ip ipsec identity add peer=ikev2-peer auth-method=eap-radius certificate=ikev2-server,yr1,yr2,rootyr,isrgx1 my-id=auto remote-id=ignore generate-policy=port-strict mode-config=ikev2-cfg policy-template-group=ikev2-group

# ===== 6. Firewall =====
$say "adding firewall rules"
/ip firewall filter add chain=input action=accept protocol=udp dst-port=500,4500 comment="ikev2"
/ip firewall filter add chain=input action=accept protocol=ipsec-esp comment="ikev2"
/ip firewall filter add chain=forward action=accept ipsec-policy=in,ipsec comment="ikev2: from clients"
/ip firewall filter add chain=forward action=accept ipsec-policy=out,ipsec comment="ikev2: to clients"
/ip firewall nat add chain=srcnat action=masquerade src-address=$poolNet ipsec-policy=out,none comment="ikev2"
/ip firewall mangle add chain=forward action=change-mss protocol=tcp tcp-flags=syn tcp-mss=(($mss + 1) . "-65535") new-mss=$mss ipsec-policy=in,ipsec comment="ikev2"
/ip firewall mangle add chain=forward action=change-mss protocol=tcp tcp-flags=syn tcp-mss=(($mss + 1) . "-65535") new-mss=$mss ipsec-policy=out,ipsec comment="ikev2"

# Move our rules above every rule that existed before (drop rules, fasttrack).
:if ([:len $firstFilter] > 0) do={ :foreach r in=[/ip firewall filter find comment~"^ikev2"] do={ /ip firewall filter move $r destination=$firstFilter } }
:if ([:len $firstNat] > 0) do={ :foreach r in=[/ip firewall nat find comment~"^ikev2"] do={ /ip firewall nat move $r destination=$firstNat } }
:if ([:len $firstMangle] > 0) do={ :foreach r in=[/ip firewall mangle find comment~"^ikev2"] do={ /ip firewall mangle move $r destination=$firstMangle } }

:if (!$keepPort80) do={ /ip firewall filter remove [find comment="ikev2-acme"] }

# ===== 7. RADIUS =====
$say ("configuring RADIUS (accounting, interim " . $radiusInterim . ", incoming)")
/ip ipsec settings set accounting=yes interim-update=$radiusInterim xauth-use-radius=yes
# Let the panel disconnect users (CoA / Disconnect-Request, UDP 3799)
/radius incoming set accept=yes
:if ([:len $radiusAddr] > 0) do={
  :if ([:len [/radius find address=$radiusAddr]] = 0) do={
    /radius add address=$radiusAddr secret=$radiusSecret service=ipsec comment="ikev2"
  }
}
:foreach r in=[/radius find] do={
  :local svc [/radius get $r service]
  :if ([:typeof [:find $svc "ipsec"]] != "num") do={
    /radius set $r service=($svc, "ipsec")
    $say ("added ipsec to RADIUS " . [/radius get $r address])
  }
}
:local radiusCount [:len [/radius find]]

# ===== 8. Summary =====
:put ""
:put "================ IKEv2 install finished ================"
:put ("  Server / Remote ID : " . $domain)
:put ("  Client pool        : " . $poolRange . " (" . [:tostr $poolNet] . ")")
:put ("  DNS                : " . $dnsServers)
:put ("  Certificate        : " . [/certificate get [find name="ikev2-server"] acme-status])
:put ("  RADIUS servers     : " . $radiusCount)
:if ($radiusCount = 0) do={ :put "  WARNING: no RADIUS server. Set radiusAddr/radiusSecret and run again." }
:put "  Next: add this router (NAS) in the panel, then test a client."
:put "========================================================"
:log info "ikev2-install: done"
# Forget the override variables (the RADIUS secret among them).
/system script environment remove [find name~"^ikev2(Domain|PoolNet|PoolRange|Dns|RadiusAddr|RadiusSecret|Force|Interim)\$"]
}
