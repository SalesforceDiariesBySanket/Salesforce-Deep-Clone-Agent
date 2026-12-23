/**
 * Deep clone, part 2: copies a resolved plan.
 *
 * Level by level, parents first. Each new record is built field by field from the fields the
 * running user may set, then saved through a normal user-mode insert, so validation rules,
 * triggers, flows and duplicate rules all apply. The caller owns the savepoint: any failure
 * here throws, and the caller rolls everything back.
 *
 * Lookups:
 *   - to the parent in this tree          -> the new parent
 *   - to another record in this tree      -> the new copy (patched in a second pass when that
 *                                            copy does not exist yet, e.g. a self-hierarchy)
 *   - to a record outside this tree       -> the same record as the source
 */
public with sharing class DeepCloneEngine {

    public class CloneException extends Exception {}

    public class Result {
        public List<Id> rootIds = new List<Id>();
        public List<Id> createdIds = new List<Id>();
        public List<String> objectOrder = new List<String>();
        public Map<String, Integer> counts = new Map<String, Integer>();
        public List<String> warnings = new List<String>();
    }

    private class Deferred {
        SObject rec;
        String field;
        Id sourceRef;
    }

    /** Copies with an admin field rule, to look at once everything is saved. */
    private class NeverCheck {
        String objectName;
        List<String> fields = new List<String>();
        Map<Id, SObject> sourceByCopy = new Map<Id, SObject>();
    }

    /**
     * Fields that must not be sent on create.
     *   Opportunity.ContactId makes the platform add a primary contact role by itself, which
     *   would double the roles copied through OpportunityContactRoles.
     *   A line item accepts UnitPrice or TotalPrice, not both.
     *   An email's ValidatedFromAddress repeats FromAddress but only accepts this org's own senders.
     *   Its ActivityId would tie the copy to the original email's task: deleting the copy would then
     *   delete that task. Without it Salesforce makes a new task for the copy when one is needed.
     */
    private static final Map<String, Set<String>> DROP_FIELDS = new Map<String, Set<String>>{
        'emailmessage' => new Set<String>{ 'validatedfromaddress', 'activityid' },
        'opportunity' => new Set<String>{ 'contactid' },
        'opportunitylineitem' => new Set<String>{ 'totalprice' },
        'quotelineitem' => new Set<String>{ 'totalprice' }
    };

    private static Set<Id> checkedOwners = new Set<Id>();
    private static Set<Id> inactiveOwners = new Set<Id>();

    /** Rows are read once per level; all copies of a level are saved together. */
    public static Result run(DeepClonePlan.Resolved r) {
        Result res = new Result();
        List<Map<Id, Id>> idMaps = new List<Map<Id, Id>>();
        List<List<Deferred>> deferred = new List<List<Deferred>>();
        for (Integer c = 0; c < r.copies; c++) {
            idMaps.add(new Map<Id, Id>());
            deferred.add(new List<Deferred>());
        }
        Set<String> warned = new Set<String>();
        List<NeverCheck> checks = new List<NeverCheck>();

        for (DeepClonePlan.Node n : r.nodes) {
            if (n.depth == 0 && r.targetParentId != null) {
                for (Map<Id, Id> idMap : idMaps) { idMap.put(r.sourceId, r.targetParentId); }
                res.rootIds.add(r.targetParentId);
                continue;
            }
            if (n.sourceIds.isEmpty()) { continue; }
            if (Limits.getQueries() >= Limits.getLimitQueries() - 2) {
                throw new CloneException('The clone, together with the automation it started, reached the Salesforce query limit. Nothing was copied. Copy fewer related lists at once.');
            }

            DeepClonePlan.ObjInfo info = DeepClonePlan.info(n.objectName);
            String key = n.objectName.toLowerCase();
            Set<String> clears = new Set<String>();
            Map<String, String> sets = new Map<String, String>();
            for (String rule : new List<String>{ key, DeepClonePlan.ROOT }) {
                if (rule == DeepClonePlan.ROOT && n.depth > 0) { continue; }
                if (r.clearByObject.containsKey(rule)) { clears.addAll(r.clearByObject.get(rule)); }
                if (r.setByObject.containsKey(rule)) { sets.putAll(r.setByObject.get(rule)); }
            }
            if (r.neverByObject.containsKey(key)) { clears.addAll(r.neverByObject.get(key)); }
            Set<String> dropped = new Set<String>();
            if (DROP_FIELDS.containsKey(key)) { dropped.addAll(DROP_FIELDS.get(key)); }
            for (String f : sets.keySet()) { dropped.addAll(DeepClonePlan.replacedBy(info, f)); }
            Boolean personAccounts = key == 'account' && info.hasPersonAccounts;
            Boolean draftOnly = DeepClonePlan.startsAsDraft(n.objectName) && !sets.containsKey('status') && !clears.contains('status');

            // ---- read the source rows: only fields this user may read and set ---------------
            Set<String> selectFields = new Set<String>{ 'Id' };
            selectFields.addAll(info.copyFields);
            for (String f : sets.keySet()) { selectFields.add(info.settable.get(f).getName()); }
            if (personAccounts) { selectFields.add('IsPersonAccount'); }
            if (draftOnly) { selectFields.add('StatusCode'); }
            List<SObject> rows = Database.queryWithBinds(
                'SELECT ' + String.join(new List<String>(selectFields), ', ') +
                ' FROM ' + n.objectName + ' WHERE Id IN :ids ORDER BY Id',
                new Map<String, Object>{ 'ids' => n.sourceIds }, AccessLevel.USER_MODE);
            if (info.settable.containsKey('ownerid')) { findInactiveOwners(rows); }

            // ---- build the copies, field by field -------------------------------------------
            List<SObject> fresh = new List<SObject>();
            for (Integer copy = 0; copy < r.copies; copy++) {
              Map<Id, Id> idMap = idMaps[copy];
              for (SObject row : rows) {
                SObject c = info.token.newSObject();
                Boolean isPerson = personAccounts && (Boolean) row.get('IsPersonAccount');
                for (String f : info.copyFields) {
                    String lf = f.toLowerCase();
                    Object v = row.get(f);
                    Boolean isParent = f == n.parentField;
                    if (!isParent && (clears.contains(lf) || sets.containsKey(lf) || dropped.contains(lf))) { continue; }
                    if (isPerson && lf == 'name') { continue; }
                    Schema.DescribeFieldResult fd = info.settable.get(lf);
                    if (v == null) {
                        // Say "empty" out loud, or Salesforce fills in the field's default value.
                        if (fd.isNillable() && DeepClonePlan.hasDefault(fd)) { c.put(f, null); }
                        continue;
                    }

                    if (fd.getType() == Schema.DisplayType.REFERENCE) {
                        Id ref = (Id) v;
                        if (idMap.containsKey(ref)) {
                            c.put(f, idMap.get(ref));
                            continue;
                        }
                        if (r.allSourceIds.contains(ref)) {
                            // Points at a record of this tree that has no copy yet.
                            if (fd.isNillable() && fd.isUpdateable()) {
                                Deferred d = new Deferred();
                                d.rec = c;
                                d.field = f;
                                d.sourceRef = ref;
                                deferred[copy].add(d);
                                continue;
                            }
                            if (!warned.contains(key + '.' + lf)) {
                                warned.add(key + '.' + lf);
                                res.warnings.add(info.name + ' > ' + f + ' is required and points at a record that is copied later, so the copies keep pointing at the original record.');
                            }
                        }
                        if (key == 'order' && lf == 'contractid' && DeepClonePlan.losesContract(r, row)) { continue; }
                        if (lf == 'ownerid' && inactiveOwners.contains(ref)) {
                            c.put(f, UserInfo.getUserId());
                            if (!warned.contains('owner')) {
                                warned.add('owner');
                                res.warnings.add('Some source records are owned by inactive users. Their copies are owned by you.');
                            }
                            continue;
                        }
                        c.put(f, ref);
                        continue;
                    }
                    c.put(f, v);
                }
                for (String lf : sets.keySet()) {
                    Schema.DescribeFieldResult fd = info.settable.get(lf);
                    if (fd.getName() == n.parentField) { continue; }
                    c.put(fd.getName(), DeepClonePlan.convert(fd, sets.get(lf), row.get(fd.getName())));
                }
                if (draftOnly && row.get('StatusCode') != 'Draft') { c.put('Status', draftStatus(key)); }
                fresh.add(c);
              }
            }

            // ---- save through the normal user-mode path -------------------------------------
            Database.DMLOptions opts = new Database.DMLOptions();
            opts.optAllOrNone = true;
            opts.DuplicateRuleHeader.allowSave = true;
            try {
                Database.insert(fresh, opts, AccessLevel.USER_MODE);
            } catch (DmlException e) {
                throw new CloneException(explain(n, e, r.neverByObject.get(key)));
            } catch (Exception e) {
                throw new CloneException('Saving ' + n.objectName + ' records (' + label(n) + ') failed: ' + e.getMessage());
            }

            for (Integer i = 0; i < fresh.size(); i++) {
                idMaps[i / rows.size()].put(rows[Math.mod(i, rows.size())].Id, fresh[i].Id);
                res.createdIds.add(fresh[i].Id);
                if (n.depth == 0) { res.rootIds.add(fresh[i].Id); }
            }
            if (r.neverByObject.containsKey(key)) {
                NeverCheck check = new NeverCheck();
                check.objectName = n.objectName;
                for (String f : r.neverByObject.get(key)) {
                    String name = info.settable.get(f).getName();
                    if (selectFields.contains(name) && name != n.parentField && !sets.containsKey(f) && !dropped.contains(f) &&
                        !DeepClonePlan.hasDefault(info.settable.get(f))) { check.fields.add(name); }
                }
                for (Integer i = 0; i < fresh.size(); i++) { check.sourceByCopy.put(fresh[i].Id, rows[Math.mod(i, rows.size())]); }
                if (!check.fields.isEmpty()) { checks.add(check); }
            }
            if (!res.counts.containsKey(n.objectName)) {
                res.counts.put(n.objectName, 0);
                res.objectOrder.add(n.objectName);
            }
            res.counts.put(n.objectName, res.counts.get(n.objectName) + fresh.size());
        }

        patchDeferred(deferred, idMaps);
        checkNever(checks, res);
        return res;
    }

    /**
     * Salesforce or automation can work a blocked value out again (an amount from its line items,
     * a probability from its stage). The clone cannot prevent that, so it says so.
     */
    private static void checkNever(List<NeverCheck> checks, Result res) {
        Set<String> back = new Set<String>();
        for (NeverCheck check : checks) {
            if (Limits.getQueries() >= Limits.getLimitQueries() - 2) {
                res.warnings.add('There was no room left to check whether Salesforce filled in values that an admin rule never copies.');
                break;
            }
            Set<Id> ids = check.sourceByCopy.keySet();
            for (SObject copy : Database.queryWithBinds('SELECT ' + String.join(check.fields, ', ') + ' FROM ' + check.objectName + ' WHERE Id IN :ids',
                    new Map<String, Object>{ 'ids' => ids }, AccessLevel.USER_MODE)) {
                for (String f : check.fields) {
                    Object v = copy.get(f);
                    if (v != null && v == check.sourceByCopy.get(copy.Id).get(f)) { back.add(check.objectName + ' > ' + f); }
                }
            }
        }
        if (!back.isEmpty()) {
            res.warnings.add('An admin rule never copies ' + String.join(new List<String>(back), ', ') +
                ', but Salesforce filled in the same value again from other data in the copy. Check it.');
        }
    }

    private static Map<String, String> draftStatuses = new Map<String, String>();

    private static String draftStatus(String key) {
        if (!draftStatuses.containsKey(key)) { draftStatuses.put(key, queryDraftStatus(key)); }
        return draftStatuses.get(key);
    }

    private static String queryDraftStatus(String key) {
        if (key == 'contract') {
            return [SELECT ApiName FROM ContractStatus WHERE StatusCode = 'Draft' WITH SYSTEM_MODE ORDER BY SortOrder LIMIT 1].ApiName;
        }
        return [SELECT ApiName FROM OrderStatus WHERE StatusCode = 'Draft' WITH SYSTEM_MODE ORDER BY SortOrder LIMIT 1].ApiName;
    }

    /** Second pass: lookups between records of the tree whose target did not exist at insert. */
    private static void patchDeferred(List<List<Deferred>> deferred, List<Map<Id, Id>> idMaps) {
        Map<Id, SObject> byId = new Map<Id, SObject>();
        for (Integer copy = 0; copy < deferred.size(); copy++) {
            for (Deferred d : deferred[copy]) {
                Id newRef = idMaps[copy].get(d.sourceRef);
                if (newRef == null || d.rec.Id == null) { continue; }
                SObject u = byId.get(d.rec.Id);
                if (u == null) {
                    u = d.rec.getSObjectType().newSObject(d.rec.Id);
                    byId.put(d.rec.Id, u);
                }
                u.put(d.field, newRef);
            }
        }
        Map<String, List<SObject>> byType = new Map<String, List<SObject>>();
        for (SObject u : byId.values()) {
            String t = String.valueOf(u.getSObjectType());
            if (!byType.containsKey(t)) { byType.put(t, new List<SObject>()); }
            byType.get(t).add(u);
        }
        for (String t : byType.keySet()) {
            try {
                Database.update(byType.get(t), true, AccessLevel.USER_MODE);
            } catch (DmlException e) {
                throw new CloneException('The copies of ' + t + ' were created, but linking them to each other failed: ' + e.getDmlMessage(0));
            }
        }
    }

    private static void findInactiveOwners(List<SObject> rows) {
        Set<Id> toCheck = new Set<Id>();
        for (SObject row : rows) {
            Id owner = (Id) row.get('OwnerId');
            if (owner != null && owner.getSObjectType() == User.SObjectType && !checkedOwners.contains(owner)) {
                toCheck.add(owner);
            }
        }
        if (toCheck.isEmpty()) { return; }
        checkedOwners.addAll(toCheck);
        for (User u : [SELECT Id FROM User WHERE Id IN :toCheck AND IsActive = false WITH SYSTEM_MODE]) {
            inactiveOwners.add(u.Id);
        }
    }

    /** When a save error names a picklist field, its active values are the facts a fix needs. */
    private static String picklistHint(String objectName, List<String> fields) {
        String values_note = '';
        DeepClonePlan.ObjInfo info = DeepClonePlan.info(objectName);
        for (String f : fields) {
            Schema.DescribeFieldResult fd = info == null ? null : info.settable.get(f.toLowerCase());
            if (fd == null || fd.getType() != Schema.DisplayType.PICKLIST) { continue; }
            List<String> values = new List<String>();
            for (Schema.PicklistEntry pe : fd.getPicklistValues()) {
                if (pe.isActive()) { values.add(pe.getValue()); }
            }
            if (values.size() > 30) { continue; }
            values_note += ' [active values of ' + f + ': ' + String.join(values, ', ') + ']';
        }
        return values_note;
    }

    private static String label(DeepClonePlan.Node n) {
        return n.depth == 0 ? 'the record itself' : DeepClonePlan.show(n.path);
    }

    /** A save error in words the agent can act on: which object, which fields, which rule. */
    private static String explain(DeepClonePlan.Node n, DmlException e, Set<String> never) {
        List<String> parts = new List<String>();
        Set<String> seen = new Set<String>();
        for (Integer i = 0; i < e.getNumDml() && parts.size() < 5; i++) {
            String msg = e.getDmlType(i) + ': ' + e.getDmlMessage(i);
            List<String> fields = e.getDmlFieldNames(i);
            if (fields != null && !fields.isEmpty()) {
                msg += ' [fields: ' + String.join(fields, ', ') + ']';
                msg += picklistHint(n.objectName, fields);
            }
            if (seen.contains(msg)) { continue; }
            seen.add(msg);
            parts.add(msg);
        }
        return 'Saving ' + n.objectName + ' records (' + label(n) + ') failed, so nothing was copied. ' +
            String.join(parts, ' | ') + neverHint(n.objectName, never);
    }

    /** A blocked field can be the reason a save fails, in ways the schema does not tell beforehand. */
    private static String neverHint(String objectName, Set<String> never) {
        if (never == null) { return ''; }
        List<String> names = new List<String>();
        for (String f : never) { names.add(DeepClonePlan.info(objectName).settable.get(f).getName()); }
        return ' | An admin rule never copies these ' + objectName + ' fields: ' + String.join(names, ', ') +
            '. If the save needs one of them, give it a new value with setFields.';
    }
}
