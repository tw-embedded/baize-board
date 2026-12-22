map -r
FS0:
dmpstore SecureBoot -b
dmpstore SetupMode -b
#dmpstore -all -b
bcfg boot dump

#### 3 test options ####
########################
# level-2, call level-1
#\EFI\shimaa64.efi

# level-1, call level-0
\EFI\xen-loader.efi

# level-0, low
#xen -cfg=xen.cfg

