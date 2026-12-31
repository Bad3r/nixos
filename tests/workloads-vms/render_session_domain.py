# Copyright (c) 2026 Bad3r
"""Print the libvirt domain of a session guest that boots a kernel and an initrd.

Usage: render_session_domain.py NAME MAC CMDLINE KERNEL INITRD QEMU LOG
"""

import sys
import xml.etree.ElementTree as ET

from sbx.net import bridge_interface

name, mac, cmdline, kernel, initrd, qemu, log = sys.argv[1:]
domain = ET.Element("domain", type="kvm")
ET.SubElement(domain, "name").text = name
ET.SubElement(domain, "memory", unit="MiB").text = "128"
system = ET.SubElement(domain, "os")
ET.SubElement(system, "type", arch="x86_64", machine="q35").text = "hvm"
ET.SubElement(system, "kernel").text = kernel
ET.SubElement(system, "initrd").text = initrd
ET.SubElement(system, "cmdline").text = f"console=ttyS0 panic=-1 {cmdline}"
# Without ACPI, q35's PCIe root ports leave the NIC powered off.
features = ET.SubElement(domain, "features")
ET.SubElement(features, "acpi")
ET.SubElement(features, "apic")
devices = ET.SubElement(domain, "devices")
ET.SubElement(devices, "emulator").text = qemu
devices.append(bridge_interface("vn-sbx", mac))
serial = ET.SubElement(devices, "serial", type="file")
ET.SubElement(serial, "source", path=log)
ET.SubElement(serial, "target", port="0")
ET.SubElement(devices, "memballoon", model="none")
print(ET.tostring(domain, encoding="unicode"))
