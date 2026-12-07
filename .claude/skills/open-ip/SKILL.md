---
name: open-ip
description: Find, explain and integrate the open IP in this repository (which IP fits, ports, registers, timing, SystemVerilog instantiation, C register header, run its testbench). Use for any question about an IP in rtl/ or docs/ip/.
---
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Open IP

Use the `open-ip` MCP tools when they are connected (`.mcp.json` registers them). If
they are not, call the same tools from the shell; the output is JSON:

```bash
python3 agent/tool.py list                                   # tools and their arguments
python3 agent/tool.py search_ips query="boot flash"
python3 agent/tool.py get_ip name=QSPI_XIP
python3 agent/tool.py get_interface name=UART variant=apb
python3 agent/tool.py get_registers name=UART
python3 agent/tool.py read_doc name=UART kind=spec section=Timing
python3 agent/tool.py gen_instance name=UART variant=apb prefix=uart0_ 'params={"BAUD":"921_600"}'
python3 agent/tool.py gen_c_header name=UART base_addr=0x40010000
python3 agent/tool.py run_flow name=UART target=sim
```

Steps:

1. Find the IP with `search_ips`, confirm with `get_ip`.
2. Answer from `get_interface`, `get_registers` and `read_doc`; cite the file.
3. For integration, generate code with `gen_instance` / `gen_c_header` instead of
   writing port lists or offsets by hand.
4. Check with `run_flow` (`sim`, `apb`, `syn`) and report PASS/FAIL.

The IPs are compact educational implementations, not full-spec production
controllers; say so when production use comes up. Commercial IP is not in this
repository.
