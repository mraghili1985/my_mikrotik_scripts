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
  :if ([:len $acl] > 0) do={ /ip service set [find name="www"] available-from=$acl }
} on-error={}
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
