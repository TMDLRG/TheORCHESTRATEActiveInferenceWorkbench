// The grant step of tools/librechat_seed/globalize.py as it was before #126 was fixed
// (commit 6f5b2eb), unchanged. {agent_list} and {group_list} are filled in by the test.
    const ownerAgent  = db.accessroles.findOne({ accessRoleId: "agent_editor" });
    const ownerGroup  = db.accessroles.findOne({ accessRoleId: "promptGroup_editor" });
    if (!ownerAgent || !ownerGroup) {
      print("[grant] WARN accessroles missing; re-seed LibreChat roles first");
    }
    const agentOids = {agent_list}.map(s => ObjectId(s));
    const groupOids = {group_list}.map(s => ObjectId(s));
    const users = db.users.find({}, {_id: 1, email: 1}).toArray();
    let a = 0, g = 0;
    for (const u of users) {
      for (const aid of agentOids) {
        const r = db.aclentries.updateOne(
          { principalId: u._id, principalType: "user", resourceId: aid, resourceType: "agent" },
          {
            $set: {
              principalModel: "User",
              resourceType: "agent",
              principalType: "user",
              principalId: u._id,
              resourceId: aid,
              roleId: ownerAgent._id,
              permBits: 3,
              grantedBy: u._id,
              grantedAt: new Date(),
              updatedAt: new Date()
            },
            $setOnInsert: { createdAt: new Date() }
          },
          { upsert: true }
        );
        if (r.upsertedId || r.modifiedCount) a++;
      }
      for (const gid of groupOids) {
        const r = db.aclentries.updateOne(
          { principalId: u._id, principalType: "user", resourceId: gid, resourceType: "promptGroup" },
          {
            $set: {
              principalModel: "User",
              resourceType: "promptGroup",
              principalType: "user",
              principalId: u._id,
              resourceId: gid,
              roleId: ownerGroup._id,
              permBits: 3,
              grantedBy: u._id,
              grantedAt: new Date(),
              updatedAt: new Date()
            },
            $setOnInsert: { createdAt: new Date() }
          },
          { upsert: true }
        );
        if (r.upsertedId || r.modifiedCount) g++;
      }
    }
    print("granted agent ACL entries: " + a);
    print("granted promptGroup ACL entries: " + g);
    print("users reached: " + users.length);
