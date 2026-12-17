# =====================================================================
#  Removes everything ikev2-install.rsc created.
#  Usage:  /import file-name=ikev2-uninstall.rsc verbose=no
#  Certificates are kept by default (Let's Encrypt limits new requests).
#  RADIUS entries, clock and NTP are not changed.
# =====================================================================
{
:local removeCerts false

/ip ipsec identity remove [find peer="ikev2-peer"]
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

# Renewal helper: put the www limit back before removing it
:do {
  :local acl [/system script get [find name="ikev2-acme-www"] comment]
  :local prop "available-from"
  :do { :local x [/ip service get [find name="www"] available-from] } on-error={ :set prop "address" }
  # built with :parse so an older RouterOS (property "address") can load this file
  :if ([:len $acl] > 0) do={ [[:parse ("/ip service set [find name=\"www\"] " . $prop . "=" . $acl)]] }
} on-error={}
:do {
  :local c [/system script get [find name="ikev2-acme-nat"] comment]
  :local s [:find $c ";"]
  :local state [:pick $c ($s + 1) [:len $c]]
  :if ($state != "no" && $state != "skip") do={
    :foreach i in=[:toarray [:pick $c 0 $s]] do={ :do { /ip firewall nat enable [:toid $i] } on-error={} }
    :put "ikev2: port 80 forwarding back on"
  }
} on-error={}
/system scheduler remove [find name="ikev2-acme-nat"]
/system script remove [find name="ikev2-acme-nat"]
/system scheduler remove [find name="ikev2-acme-www"]
/system script remove [find name="ikev2-acme-www"]

:if ($removeCerts) do={
  /certificate remove [find name="ikev2-server"]
  /certificate remove [find name="yr1"]
  /certificate remove [find name="yr2"]
  /certificate remove [find name="rootyr"]
  /certificate remove [find name="isrgx1"]
}
:put "[ikev2] removed"
}
