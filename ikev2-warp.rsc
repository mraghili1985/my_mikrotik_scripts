# =====================================================================
#  WARP exit for IKEv2 users - add-on for ikev2-install.rsc
#  RouterOS v7.13+ (needs :deserialize)
#
#  Sends the internet traffic of IKEv2 clients out through Cloudflare
#  WARP (WireGuard). The router's own traffic and its other tunnels are
#  not changed. If WARP stops answering, users go out directly until it
#  is back (netwatch).
#
#  Install:  /import file-name=ikev2-warp.rsc verbose=no
#  Remove:   :global ikev2WarpRemove true
#            /import file-name=ikev2-warp.rsc verbose=no
#  New WARP account (when the old one stops answering):
#            :global ikev2WarpRenew true
#            /import file-name=ikev2-warp.rsc verbose=no
#  Use a profile made with wgcf (wgcf register; wgcf generate) instead
#  of registering from the router. Values from wgcf-profile.conf:
#            :global ikev2WarpKey "<PrivateKey>"
#            :global ikev2WarpAddr6 "<IPv6 from Address, optional>"
#            :global ikev2WarpAddr4 "172.16.0.2"   (optional, default)
#            :global ikev2WarpPeerKey "<PublicKey>" (optional, default)
#            /import file-name=ikev2-warp.rsc verbose=no
#
#  Safe to re-run: the WARP registration (interface wg-warp) is kept,
#  everything else is rebuilt. Objects: interface wg-warp, routing table
#  ikev2-warp, comments starting with "warp-ikev2".
# =====================================================================
{
# ------------------------- SETTINGS ----------------------------------
# Checked through WARP every 10s. Only the router's own traffic to this
# address goes through WARP.
:local probeHost 1.0.0.1
# Destinations that never go through WARP (besides the router itself
# and the client pool).
:local bypass {"10.0.0.0/8";"172.16.0.0/12";"192.168.0.0/16";"100.64.0.0/10"}
# Cloudflare WARP registration API and WireGuard endpoint. A host name
# is resolved by the router, so it follows Cloudflare's address changes.
:local apiUrl "https://api.cloudflareclient.com/v0a2158/reg"
:local endpointHost "engage.cloudflareclient.com"
:local endpointPort 2408
:local remove false
:local renew false
# wgcf profile (empty key: register from the router instead).
:local wgKey ""
:local wgAddr4 "172.16.0.2"
:local wgAddr6 ""
:local wgPeerKey "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="
# ---------------------------------------------------------------------
:global ikev2WarpRemove
:global ikev2WarpRenew
:global ikev2WarpKey
:global ikev2WarpAddr4
:global ikev2WarpAddr6
:global ikev2WarpPeerKey
:if ($ikev2WarpRemove = true || $ikev2WarpRemove = "yes") do={ :set remove true }
:if ($ikev2WarpRenew = true || $ikev2WarpRenew = "yes") do={ :set renew true }
:if ([:len $ikev2WarpKey] > 0) do={ :set wgKey [:tostr $ikev2WarpKey] }
:if ([:len $ikev2WarpAddr4] > 0) do={ :set wgAddr4 [:tostr $ikev2WarpAddr4] }
:if ([:len $ikev2WarpAddr6] > 0) do={ :set wgAddr6 [:tostr $ikev2WarpAddr6] }
:if ([:len $ikev2WarpPeerKey] > 0) do={ :set wgPeerKey [:tostr $ikev2WarpPeerKey] }
# the key is a secret: do not leave it in a global variable
/system script environment remove [find name~"^ikev2Warp(Remove|Renew|Key|Addr4|Addr6|PeerKey)\$"]
# "172.16.0.2/32" from the profile -> "172.16.0.2"
:if ([:typeof [:find $wgAddr4 "/"]] = "num") do={ :set wgAddr4 [:pick $wgAddr4 0 [:find $wgAddr4 "/"]] }
:if ([:typeof [:find $wgAddr6 "/"]] = "num") do={ :set wgAddr6 [:pick $wgAddr6 0 [:find $wgAddr6 "/"]] }

:local say do={ :put ("[warp] " . $1); :log info ("ikev2-warp: " . $1) }

# ===== Remove what an earlier run built (the registration stays) =====
/tool netwatch remove [find comment="warp-ikev2"]
/ip firewall mangle remove [find comment~"^warp-ikev2"]
/ip route remove [find comment~"^warp-ikev2"]
/ip firewall address-list remove [find list="warp-ikev2-bypass"]

:if ($remove) do={
  /ip address remove [find interface="wg-warp"]
  :do { /ipv6 address remove [find interface="wg-warp"] } on-error={}
  /interface wireguard peers remove [find interface="wg-warp"]
  /interface wireguard remove [find name="wg-warp"]
  /routing table remove [find name="ikev2-warp"]
  $say "removed, IKEv2 users go out directly again"
} else={

# ===== 1. Checks =====
:do { :local x [:deserialize from=json "[1]"] } on-error={ :error "RouterOS 7.13 or newer is needed" }
:local tpl [/ip ipsec policy find where group="ikev2-group" template=yes]
:if ([:len $tpl] = 0) do={ :error "IKEv2 is not installed here (run ikev2-install.rsc first)" }
:if ([:len $wgKey] > 0) do={
  :if ([:len $wgKey] != 44 || [:pick $wgKey 43 44] != "=") do={ :error "ikev2WarpKey is not a WireGuard private key (44 characters ending in =)" }
  :if ([:len $wgPeerKey] != 44) do={ :error "ikev2WarpPeerKey is not a WireGuard public key" }
  :if ([:typeof [:toip $wgAddr4]] != "ip") do={ :error ("ikev2WarpAddr4 is not an IPv4 address: " . $wgAddr4) }
  :if ([:len $wgAddr6] > 0 && [:typeof [:toip6 $wgAddr6]] != "ip6") do={ :error ("ikev2WarpAddr6 is not an IPv6 address: " . $wgAddr6) }
}
:local poolNet [/ip ipsec policy get [:pick $tpl 0] dst-address]
$say ("IKEv2 client network: " . [:tostr $poolNet])

# ===== 2. WireGuard interface and WARP registration =====
:local registered ([:len [/interface wireguard find name="wg-warp"]] > 0 && [:len [/interface wireguard peers find interface="wg-warp"]] > 0 && [:len [/ip address find interface="wg-warp"]] > 0)
:if ($renew) do={ :set registered false; $say "new WARP account requested" }
:if ([:len $wgKey] > 0) do={
  # ----- profile made with wgcf -----
  /ip address remove [find interface="wg-warp"]
  :do { /ipv6 address remove [find interface="wg-warp"] } on-error={}
  /interface wireguard peers remove [find interface="wg-warp"]
  /interface wireguard remove [find name="wg-warp"]
  /interface wireguard add name=wg-warp mtu=1280 private-key=$wgKey comment="warp-ikev2"
  /ip address add address=($wgAddr4 . "/32") interface=wg-warp comment="warp-ikev2"
  :if ([:len $wgAddr6] > 0) do={
    :do { /ipv6 address add address=($wgAddr6 . "/128") interface=wg-warp advertise=no comment="warp-ikev2" } on-error={ $say "IPv6 is off on this router, skipping the IPv6 address" }
  }
  /interface wireguard peers add interface=wg-warp name=warp public-key=$wgPeerKey endpoint-address=$endpointHost endpoint-port=$endpointPort allowed-address=0.0.0.0/0,::/0 persistent-keepalive=25s comment="warp-ikev2 wgcf"
  $say ("wgcf profile loaded: address " . $wgAddr4 . " " . $wgAddr6 . ", endpoint " . $endpointHost . ":" . $endpointPort)
} else={
:if ($registered) do={
  $say "wg-warp already registered, keeping it"
  # older installs: endpoint by host name, IPv6 allowed
  /interface wireguard peers set [find interface="wg-warp"] endpoint-address=$endpointHost endpoint-port=$endpointPort allowed-address=0.0.0.0/0,::/0
} else={
  /ip address remove [find interface="wg-warp"]
  :do { /ipv6 address remove [find interface="wg-warp"] } on-error={}
  /interface wireguard peers remove [find interface="wg-warp"]
  /interface wireguard remove [find name="wg-warp"]
  /interface wireguard add name=wg-warp mtu=1280 comment="warp-ikev2"
  :local pub [/interface wireguard get [find name="wg-warp"] public-key]
  :local body ("{\"install_id\":\"\",\"fcm_token\":\"\",\"tos\":\"" . [/system clock get date] . "T00:00:00.000Z\",\"key\":\"" . $pub . "\",\"type\":\"Android\",\"locale\":\"en_US\"}")
  $say "registering a free WARP account"
  :local r
  :do {
    :set r [/tool fetch url=$apiUrl http-method=post http-header-field="Content-Type: application/json,User-Agent: okhttp/3.12.1,CF-Client-Version: a-6.30-3596" http-data=$body output=user as-value]
  } on-error={
    /interface wireguard remove [find name="wg-warp"]
    :error "Cannot reach the WARP API (api.cloudflareclient.com)"
  }
  :local j [:deserialize from=json ($r->"data")]
  :local cfg ($j->"config")
  :local ifc ($cfg->"interface")
  :local addrs ($ifc->"addresses")
  :local addr ($addrs->"v4")
  :local addr6 [:tostr ($addrs->"v6")]
  :local peerKey ""
  :local ep ""
  :foreach p in=($cfg->"peers") do={
    :if ([:len $peerKey] = 0) do={
      :set peerKey ($p->"public_key")
      :local e ($p->"endpoint")
      :set ep ($e->"v4")
    }
  }
  :if ([:len $peerKey] = 0 || [:len $addr] = 0 || [:len $ep] = 0) do={
    /interface wireguard remove [find name="wg-warp"]
    :error ("Unexpected WARP API answer: " . [:pick ($r->"data") 0 300])
  }
  /ip address add address=($addr . "/32") interface=wg-warp comment="warp-ikev2"
  # IPv6 address of the account (only if IPv6 is on in this router)
  :if ([:len $addr6] > 0) do={
    :do { /ipv6 address add address=($addr6 . "/128") interface=wg-warp advertise=no comment="warp-ikev2" } on-error={ $say "IPv6 is off on this router, skipping the IPv6 address" }
  }
  /interface wireguard peers add interface=wg-warp name=warp public-key=$peerKey endpoint-address=$endpointHost endpoint-port=$endpointPort allowed-address=0.0.0.0/0,::/0 persistent-keepalive=25s comment=("warp-ikev2 id=" . ($j->"id"))
  $say ("registered: address " . $addr . " " . $addr6 . ", endpoint " . $endpointHost . ":" . $endpointPort)
}
}

# ===== 3. Routing =====
:if ([:len [/routing table find name="ikev2-warp"]] = 0) do={ /routing table add name=ikev2-warp fib }
/ip route add dst-address=0.0.0.0/0 gateway=wg-warp routing-table=ikev2-warp comment="warp-ikev2"
/ip route add dst-address=$probeHost gateway=wg-warp comment="warp-ikev2 probe"

:foreach b in=$bypass do={ /ip firewall address-list add list=warp-ikev2-bypass address=$b }
/ip firewall address-list add list=warp-ikev2-bypass address=$poolNet

# IKEv2 clients -> WARP (not the router, not the bypass list)
/ip firewall mangle add chain=prerouting action=mark-routing new-routing-mark=ikev2-warp passthrough=yes src-address=$poolNet dst-address-type=!local dst-address-list=!warp-ikev2-bypass comment="warp-ikev2"
# WARP MTU is 1280: fit TCP to it
/ip firewall mangle add chain=forward action=change-mss new-mss=clamp-to-pmtu passthrough=yes protocol=tcp tcp-flags=syn out-interface=wg-warp comment="warp-ikev2 mss"

# ===== 4. Fallback =====
/tool netwatch add host=$probeHost type=icmp interval=10s comment="warp-ikev2" up-script="/ip firewall mangle enable [find comment=\"warp-ikev2\"]; :log info \"ikev2-warp: WARP up, IKEv2 users go out through WARP\"" down-script="/ip firewall mangle disable [find comment=\"warp-ikev2\"]; :log warning \"ikev2-warp: WARP down, IKEv2 users go out directly\""

# ===== 5. Check =====
$say "checking WARP"
:delay 5s
:local ok [/ping $probeHost count=3 interval=500ms]
:put ""
:put "================ WARP for IKEv2 ================"
:put ("  Clients          : " . [:tostr $poolNet] . " -> wg-warp")
:put ("  Last handshake   : " . [:tostr [/interface wireguard peers get [find interface="wg-warp"] last-handshake]])
:put ("  Ping " . $probeHost . " via WARP: " . $ok . "/3")
:if ($ok = 0) do={ :put "  WARP does not answer yet: users go out directly until it does." }
:put "================================================"
}
}
