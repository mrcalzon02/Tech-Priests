# 1512 movement intent diagnostic procedure

This is an observation-only development tool to distinguish the accepted
movement goal, actual native command and real displacement. It does not attempt
to correct movement speed, steer a unit or declare a normal detour a defect.

## Owner sandbox capture

Use the development candidate containing 1512 (not released 1.0.4). In a disposable
copy of the existing sandbox save:

- Select a Cogitator Station or its priest. Run `/tp-movement-trace start 3600`
  to record that original unit for 60 simulated seconds, or
  `/tp-movement-trace all 3600` for up to 16 originals. Administrator only.
- Reproduce the wrong-direction/slingshot behavior. `/tp-movement-trace status`
  gives first observed away/excess tick and maximum step/home distance.
- Run `/tp-movement-trace dump`. This stops capture and exports at most 24 records
  per simulation tick to `script-output/tech-priests/movement-intent-1512-<start>.jsonl`.
  Wait for the explicit export-complete log or status exporting=false, with
  trace-end in the JSONL. Upload the file and current Factorio log. The command
  `stop` stops collection without exporting. Starting another capture replaces
  the previous capture only if no export is in progress.

## Readout

Rows identify original station and priest, monotonic sequence and game tick.
Join intent-offered, intent-planned and intent-result by offer sequence. A true
result may be a retained incumbent, not acceptance of the caller's requested
goal. Compare the live request against the actual before/after native command.
For each sample, signed distance change >0 means farther from an unchanged
accepted waypoint; dot <0 means motion away from its vector. Compare separately
with the unchanged native command destination. A changed request/command or
normal obstacle detour can explain a temporary reversal. Observed runtime
`speed` is maximum unit speed; `effective_speed` is native effective movement
speed, both tiles/tick. Compare these with actual displacement, prototype speed,
group/distraction command and native moving state. The first excessive event
(>1 tile/tick) and first sustained away event (12 sampled ticks and >=2 tiles)
freeze bounded prehistory; later recent samples remain separate.

Evidence branches:
- Accepted and issued native goals disagree: identify deferred, stale,
  bypassed or competing command writer by sequence and caller.
- Native command matches the accepted goal, but native distraction/group differs:
  inspect native AI authority and origin of that grouping/distraction.
- Runtime speed rises while prototype stays fixed: inspect actual native speed
  writers and modifiers, including other mods. Runtime speed is not necessarily
  actual displacement.
- Displacement exceeds runtime effective speed without a matching command
  change: investigate position writers, collision/transport and native engine
  movement, separating ordinary detour from a real relocation.
- Request vanishes but original body continues moving: examine explicit stop,
  expiry, command readback and owner handoff.

API field checks: Factorio 2.1.25 LuaEntity speed/effective_speed and
LuaCommandable command, distraction_command, parent_group and moving_state.
Caller metadata uses debug.getinfo when available, owner/reason otherwise.
No saved functions, engine command objects or unbounded sticker enumeration.
Diagnostic overhead is excluded from FPS/UPS acceptance runs. No gameplay
change or new release is authorized by enabling this trace.
