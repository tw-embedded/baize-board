map -r
FS0:
dmpstore SecureBoot -b
dmpstore SetupMode -b
#dmpstore -all -b
xen -cfg=xen.cfg
