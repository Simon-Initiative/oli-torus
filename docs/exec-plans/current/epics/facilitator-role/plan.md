# Facilitator Role Epic Plan

See the [epic overview](overview.md) for scope.

1. Deliver [role designation](role-designation/designation.md) first. It owns both database fields, the section opt-in checkbox, the student Actions role editor, and LTI launch handling for manual overrides.
2. Implement [Facilitator permissions](facilitator/torus-facilitator-permissions.md) using the section setting and assigned enrollment roles from the first story. This story owns effective-role precedence, Facilitator dashboard access, and Delivery authorization.
3. Build the enrollment lifecycle and NRPS synchronization in the phases described in the [roster synchronization plan](nrps-roster-sync/plan.md). Retrieval and reconciliation design can proceed while the role editor is developed. Verify lifecycle authorization and override behavior together before enabling roster writes.
