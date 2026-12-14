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
# Cloudflare WARP registration API and WireGuard port.
:local apiUrl "https://api.cloudflareclient.com/v0a2158/reg"
:local endpointPort 2408
:local remove false
# ---------------------------------------------------------------------
:global ikev2WarpRemove
:if ($ikev2WarpRemove = true || $ikev2WarpRemove = "yes") do={ :set remove true }

:local say do={ :put ("[warp] " . $1); :log info ("ikev2-warp: " . $1) }

# ===== Remove what an earlier run built (the registration stays) =====
/tool netwatch remove [find comment="warp-ikev2"]
/ip firewall mangle remove [find comment~"^warp-ikev2"]
/ip route remove [find comment~"^warp-ikev2"]
/ip firewall address-list remove [find list="warp-ikev2-bypass"]

:if ($remove) do={
  /ip address remove [find interface="wg-warp"]
  /interface wireguard peers remove [find interface="wg-warp"]
  /interface wireguard remove [find name="wg-warp"]
  /routing table remove [find name="ikev2-warp"]
  /system script environment remove [find name="ikev2WarpRemove"]
  $say "removed, IKEv2 users go out directly again"
} else={

# ===== 1. Checks =====
:do { :local x [:deserialize from=json "[1]"] } on-error={ :error "RouterOS 7.13 or newer is needed" }
:local tpl [/ip ipsec policy find where group="ikev2-group" template=yes]
:if ([:len $tpl] = 0) do={ :error "IKEv2 is not installed here (run ikev2-install.rsc first)" }
:local poolNet [/ip ipsec policy get [:pick $tpl 0] dst-address]
$say ("IKEv2 client network: " . [:tostr $poolNet])

# ===== 2. WireGuard interface and WARP registration =====
:local registered ([:len [/interface wireguard find name="wg-warp"]] > 0 && [:len [/interface wireguard peers find interface="wg-warp"]] > 0 && [:len [/ip address find interface="wg-warp"]] > 0)
:if ($registered) do={
  $say "wg-warp already registered, keeping it"
} else={
  /ip address remove [find interface="wg-warp"]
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
  :local epIp [:pick $ep 0 [:find $ep ":"]]
  /ip address add address=($addr . "/32") interface=wg-warp comment="warp-ikev2"
  /interface wireguard peers add interface=wg-warp name=warp public-key=$peerKey endpoint-address=$epIp endpoint-port=$endpointPort allowed-address=0.0.0.0/0 persistent-keepalive=25s comment=("warp-ikev2 id=" . ($j->"id"))
  $say ("registered: address " . $addr . ", endpoint " . $epIp . ":" . $endpointPort)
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
