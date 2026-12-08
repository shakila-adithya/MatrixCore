# Proposed Mode A configuration update command

Status: **Approved and implemented in the dual-control build.** The packet below is the approved update contract.

## Capability audit

Before this extension, version `01` supported only snapshot reads. The only UART write went through `pc_request`, which updates the input and engine registers, freezes those operands, and enters the inference launch state. A legacy inference command used for a slider edit would therefore start an inference and replace the completed result and cycle counters. It also has no sequence number or configuration revision to guard a stale edit.

## Proposed framing

Add opcode `02`, **Update configuration**, to the existing version `01` envelope. It atomically updates the four signed INT8 inputs and the selected inference engine without starting the core. Preserve opcode `01` and both legacy packet layouts.

```text
Request   A5 6D | 01 | 02 | sequence:u16 | 09 | payload[9]  | CRC16
Response  6D A5 | 01 | 02 | sequence:u16 | 3C | payload[60] | CRC16
```

| Request payload offset | Type | Value |
|---|---|---|
| 0–3 | uint32 | Expected configuration revision from the last validated FPGA snapshot |
| 4 | uint8 | Engine 0 Sequential, 1 Broadcast Parallel, or 2 Systolic. Send the selected engine to change only inputs |
| 5–8 | four int8 | F1 sepal length, F2 sepal width, F3 petal length, F4 petal width, all quantized |

Multibyte fields use little-endian order. CRC-16/CCITT-FALSE covers version through payload. A sample 18-byte request with sequence `0x1234`, revision 0, engine 2, and inputs `[-128, 127, -1, 1]` is `A5 6D 01 02 34 12 09 00 00 00 00 02 80 7F FF 01 35 A2`.

## Acceptance and replies

Validate the full frame and CRC before examining the operation. Use the existing malformed-frame behavior and receive deadlines. For a valid envelope, evaluate version, opcode, and length first. At commit, require qualified PC Control, no pending handoff, an idle inference core, a matching configuration revision, and a valid engine. Reject a request if a source handoff has become pending before commit, even when its header arrived earlier.

The 69-byte response echoes the opcode and sequence. It uses the existing 60-byte snapshot payload layout with these status values at offset zero.

| Status | Meaning |
|---|---|
| 0 | Accepted. Bytes 1–59 contain one coherent post-commit snapshot |
| 1 | Unsupported version |
| 2 | Unsupported opcode |
| 3 | Invalid payload length |
| 4 | PC Control unavailable or handoff pending |
| 5 | Inference busy |
| 6 | Configuration revision mismatch |
| 7 | Invalid engine |

A rejected update preserves accepted state and returns zeros in bytes 1–59, consistent with existing framed status errors. A real change increments the configuration revision once, marks any previous result stale, and updates the board's input pages. An identical update keeps the revision and result freshness. Both successful cases preserve the completed result record and result ID. The success snapshot is captured only after the state controller acknowledges the update.

## Host and UI sequencing

One pySerial session owns the connection and sends one outstanding request at a time. The host allocates a sequence, checks the echoed opcode and sequence, and validates the frame before publishing any FPGA state. Poll opcode `01` about every 100 ms in both modes. Configure the four committed fields from decoded snapshots using a clearly labelled INT8 view. Keep browser-entered centimetre values as a separate draft. Preserve the legacy inference requests for the explicit FPGA run after editing.

Send updates only while connected in PC Control. After a revision conflict, timeout, reconnect, or observed reset, fetch a fresh snapshot. A lost reply leaves the update outcome uncertain, so the host clears pending writes and reconciles state without automatically replaying them. A sequence identifies a reply and is not a duplicate-write token. Revisions wrap and can restart after a reset.

The earlier read-only snapshot build returns status 2 for opcode `02`. The server enables the live synchronization interface when started with `--dual`, which expects the updated dual-control firmware. The original inference firmware works with `--port` alone.
