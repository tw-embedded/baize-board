map -r
FS0:
dmpstore SecureBoot -b
dmpstore SetupMode -b
#dmpstore -all -b
bcfg boot dump
xen -cfg=xen.cfg
