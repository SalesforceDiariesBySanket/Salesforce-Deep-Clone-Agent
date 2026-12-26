/**
 * Deep clone, part 2: copies a resolved plan.
 *
 * Level by level, parents first. Each new record is built field by field from the fields the
 * running user may set, then saved through a normal user-mode insert, so validation rules,
 * triggers, flows and duplicate rules all apply. The caller owns the savepoint: any failure
 * here throws, and the caller rolls everything back.
 *
 * run() copies a whole plan in one transaction. DeepCloneBackground copies a large plan part by
 * part with the same methods: checkUnchanged() and saveUnits() for the records, linkNow() and
 * finishUnits() for the lookups between them.
 *
 * Which records are copied, and under which parent, is what the plan said: a source record that is gone,
 * no longer fits the filter of the plan or hangs under another parent stops the clone. Field values are
 * read when a record is copied.
 *
 * Lookups:
 *   - to the parent in this tree          -> the copy of the parent it had in the plan
 *   - to another record in this tree      -> the new copy. When that copy does not exist yet (a
 *                                            self-hierarchy), the lookup is set as soon as it does: in the
 *                                            same transaction, or, for a copy made in a later part of a
 *                                            background clone, at the end, from the source as it is then
 *   - to a record outside this tree       -> the same record as the source
 *
 * Two things are checked before a clone says it is done, because automation, or in the background a person,
 * can change the copies while the clone works: a lookup the clone set afterwards is read back, and the
 * records it made are counted. A link that was changed again, or a copy that is gone, makes the clone fail.
 *
 * One thing is checked before a list is copied: that it is still empty under the new records. Saving a
 * record can make its children too (a trigger or a flow, a default team, the schedule of a product), and
 * copying the source's children on top would double them without a word. So the clone stops and says which
 * list it was, unless the plan accepts that for the list (acceptAutomation). See requireEmptyList.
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

    /** One record to make: this source record, for this copy. */
    public class Unit {
        public Integer copy;
        public Id sourceId;
        /** Once the record exists: its lookups that still wait for the copy they point at. */
        public Set<String> waits = new Set<String>();
        public Unit(Integer copy, Id sourceId) {
            this.copy = copy;
            this.sourceId = sourceId;
        }
    }

    /** What one transaction of a clone knows. */
    public class Context {
        public DeepClonePlan.Resolved r;
        public Result res = new Result();
        /** per copy: source record -> its new record */
        public List<Map<Id, Id>> idMaps = new List<Map<Id, Id>>();
        /** set in the background: a source edited after this moment gets a warning */
        public Datetime startedAt;
        private List<Deferred> deferred = new List<Deferred>();
        private List<NeverCheck> checks = new List<NeverCheck>();
        private Set<String> warned = new Set<String>();

        public Context(DeepClonePlan.Resolved r) {
            this.r = r;
            for (Integer c = 0; c < r.copies; c++) {
                idMaps.add(new Map<Id, Id>());
                if (r.targetParentId != null) { idMaps[c].put(r.sourceId, r.targetParentId); }
            }
        }

        private void warnOnce(String key, String text) {
            if (warned.add(key)) { res.warnings.add(text); }
        }
    }

    private class Deferred {
        SObject rec;
        String field;
        Id sourceRef;
        Integer copy;
    }

    /** Which fields of one level are not copied as they are. */
    private class Rules {
        Set<String> clears = new Set<String>();
        Map<String, String> sets = new Map<String, String>();
        Set<String> dropped = new Set<String>();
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
     *   delete that task. Without it Salesforce makes a new task for the copy, see dropNewTasks.
     */
    private static final Map<String, Set<String>> DROP_FIELDS = new Map<String, Set<String>>{
        'emailmessage' => new Set<String>{ 'validatedfromaddress', 'activityid' },
        'opportunity' => new Set<String>{ 'contactid' },
        'opportunitylineitem' => new Set<String>{ 'totalprice' },
        'quotelineitem' => new Set<String>{ 'totalprice' }
    };

    /** How many records of automation the clone counts before it says "more than". */
    private static final Integer MOST_FOUND = 1000;

    private static Set<Id> checkedOwners = new Set<Id>();
    private static Set<Id> inactiveOwners = new Set<Id>();

    /**
     * Rows are read once per level; all copies of a level are saved together. With a target parent there
     * is no new top record: rootIds stays empty, because the target was there before.
     */
    public static Result run(DeepClonePlan.Resolved r) {
        Context ctx = new Context(r);
        for (DeepClonePlan.Node n : r.nodes) {
            if (n.sourceIds.isEmpty() || (n.depth == 0 && r.targetParentId != null)) { continue; }
            if (Limits.getQueries() >= Limits.getLimitQueries() - 3) {
                throw new CloneException('The clone, together with the automation it started, reached the Salesforce query limit.');
            }
            List<Unit> units = new List<Unit>();
            for (Integer copy = 0; copy < r.copies; copy++) {
                for (Id sourceId : n.sourceIds) { units.add(new Unit(copy, sourceId)); }
            }
            saveUnits(ctx, n, units);
        }
        linkDeferred(ctx);
        warnAboutReturned(checkNever(ctx), ctx.res);
        requireAll(ctx.res.createdIds);
        return ctx.res;
    }

    private static Rules rulesFor(DeepClonePlan.Resolved r, DeepClonePlan.Node n, DeepClonePlan.ObjInfo info) {
        Rules out = new Rules();
        String key = n.objectName.toLowerCase();
        // First what is said about the object, then, for the top record, what is said about the record itself:
        // the second one wins, also when it leaves a field empty that the first one gave a value.
        for (String rule : new List<String>{ key, DeepClonePlan.ROOT }) {
            if (rule == DeepClonePlan.ROOT && n.depth > 0) { continue; }
            if (r.clearByObject.containsKey(rule)) {
                out.clears.addAll(r.clearByObject.get(rule));
                if (rule == DeepClonePlan.ROOT) {
                    for (String f : r.clearByObject.get(rule)) { out.sets.remove(f); }
                }
            }
            if (r.setByObject.containsKey(rule)) { out.sets.putAll(r.setByObject.get(rule)); }
        }
        if (r.neverByObject.containsKey(key)) { out.clears.addAll(r.neverByObject.get(key)); }
        if (DROP_FIELDS.containsKey(key)) { out.dropped.addAll(DROP_FIELDS.get(key)); }
        for (String f : out.sets.keySet()) { out.dropped.addAll(DeepClonePlan.replacedBy(info, f)); }
        return out;
    }

    /** Only fields the copy loop would take from the source. Explicit values and clears win. */
    public static Set<String> shiftableDates(DeepClonePlan.Resolved r, DeepClonePlan.Node n, DeepClonePlan.ObjInfo info) {
        Rules rules = rulesFor(r, n, info);
        Set<String> dates = new Set<String>();
        for (String name : info.copyFields) {
            String f = name.toLowerCase();
            if (rules.clears.contains(f) || rules.sets.containsKey(f) || rules.dropped.contains(f)) { continue; }
            Schema.SoapType kind = info.settable.get(f).getSoapType();
            if (kind == Schema.SoapType.DATE || kind == Schema.SoapType.DATETIME) {
                dates.add(f);
                rules.dropped.addAll(DeepClonePlan.dateAliases(info, f));
            }
        }
        dates.removeAll(rules.dropped);
        return dates;
    }

    private static Map<Id, SObject> readByIds(String objectName, Set<String> fields, List<Unit> units, String filter) {
        Set<Id> ids = new Set<Id>();
        for (Unit u : units) { ids.add(u.sourceId); }
        return new Map<Id, SObject>(Database.queryWithBinds(
            'SELECT ' + String.join(new List<String>(fields), ', ') + ' FROM ' + objectName + ' WHERE Id IN :ids' +
            (filter == null ? '' : ' AND (' + filter + ')'),
            new Map<String, Object>{ 'ids' => ids }, AccessLevel.USER_MODE));
    }

    /** A source record of the plan that can no longer be read the way the plan found it. */
    private static String gone(DeepClonePlan.Node n, Id sourceId) {
        return 'The source record ' + sourceId + ' (' + label(n) + ') was deleted, ' +
            (n.filter == null ? '' : 'no longer fits the filter of the plan (' + n.filter + '), ') +
            'or you lost access to it, while the clone was running.';
    }

    /** Without the lookup to its parent a copy would hang nowhere, so it must still be a field this user can set. */
    private static void requireParentField(DeepClonePlan.Node n, DeepClonePlan.ObjInfo info) {
        if (n.depth > 0 && !info.copyFields.contains(n.parentField)) {
            throw new CloneException('You can no longer set ' + n.objectName + ' > ' + n.parentField +
                ', the field that puts the copies of ' + label(n) + ' under their new parent.');
        }
    }

    /**
     * Background only: a part is copied minutes after the plan was made. The plan kept one short hash for
     * every group of source records: each record with the parent it hangs under (Node.links). The groups
     * this part takes from are read again. Every record must still be there, under the same parent. What
     * is read is kept in the plan, and saveUnits holds each record against it.
     */
    public static void checkUnchanged(Context ctx, DeepClonePlan.Node n, Set<Integer> groups) {
        if (n.depth == 0 || n.links.isEmpty()) { return; }
        requireParentField(n, DeepClonePlan.info(n.objectName));
        for (Integer g : groups) {
            List<Id> ids = new List<Id>();
            for (Integer i = g * DeepClonePlan.LINK_GROUP; i < n.sourceIds.size() && i < (g + 1) * DeepClonePlan.LINK_GROUP; i++) {
                ids.add(n.sourceIds[i]);
            }
            Map<Id, Id> parentOf = new Map<Id, Id>();
            for (SObject row : Database.queryWithBinds('SELECT Id, ' + n.parentField + ' FROM ' + n.objectName + ' WHERE Id IN :ids',
                    new Map<String, Object>{ 'ids' => ids }, AccessLevel.USER_MODE)) {
                parentOf.put(row.Id, (Id) row.get(n.parentField));
            }
            for (Id i : ids) {
                if (!parentOf.containsKey(i)) { throw new CloneException(gone(n, i)); }
            }
            if (DeepClonePlan.linkHash(n.sourceIds, g, parentOf) != n.links[g]) {
                throw new CloneException('A source record of ' + label(n) + ' was moved to another parent while the clone was running. ' +
                    'Its copy would not have landed where the plan showed it.');
            }
            ctx.r.parentOf.putAll(parentOf);
        }
    }

    /** Makes the records of these units, all of one level, and remembers their new Ids in the context. */
    public static void saveUnits(Context ctx, DeepClonePlan.Node n, List<Unit> units) {
        DeepClonePlan.Resolved r = ctx.r;
        Result res = ctx.res;
        DeepClonePlan.ObjInfo info = DeepClonePlan.info(n.objectName);
        requireParentField(n, info);
        requireEmptyList(ctx, n, units, info);
        String key = n.objectName.toLowerCase();
        Rules rules = rulesFor(r, n, info);
        Set<String> clears = rules.clears;
        Map<String, String> sets = rules.sets;
        Set<String> dropped = rules.dropped;
        Set<String> dates = r.shiftFields.get(n.depth == 0 ? DeepClonePlan.ROOT : key);
        if (dates != null) {
            for (String f : dates) { dropped.addAll(DeepClonePlan.dateAliases(info, f)); }
        }
        Boolean personAccounts = key == 'account' && info.hasPersonAccounts;
        Boolean draftOnly = DeepClonePlan.startsAsDraft(n.objectName) && !sets.containsKey('status') && !clears.contains('status');

        // ---- read the source rows: only fields this user may read and set -------------------
        Set<String> selectFields = new Set<String>{ 'Id' };
        selectFields.addAll(info.copyFields);
        for (String f : sets.keySet()) { selectFields.add(info.settable.get(f).getName()); }
        if (personAccounts) { selectFields.add('IsPersonAccount'); }
        if (draftOnly) { selectFields.add('StatusCode'); }
        Boolean checkEdits = ctx.startedAt != null && DeepClonePlan.hasStamp(info);
        if (checkEdits) { selectFields.add('LastModifiedDate'); }
        // An email is read with its task, so that its copy ends up with a task only when it has one.
        Boolean emails = key == 'emailmessage' && info.copyFields.contains('ActivityId');
        // Read with the filter of the plan: a record that no longer fits it is not copied, it stops the clone.
        Map<Id, SObject> rows = readByIds(n.objectName, selectFields, units, n.filter);
        if (info.settable.containsKey('ownerid')) { findInactiveOwners(rows.values()); }

        // ---- build the copies, field by field -----------------------------------------------
        List<SObject> fresh = new List<SObject>();
        for (Unit unit : units) {
            SObject row = rows.get(unit.sourceId);
            if (row == null) { throw new CloneException(gone(n, unit.sourceId)); }
            if (checkEdits && (Datetime) row.get('LastModifiedDate') > ctx.startedAt) { warnAboutEdits(ctx, info); }
            Map<Id, Id> idMap = ctx.idMaps[unit.copy];
            SObject c = info.token.newSObject();
            Boolean isPerson = personAccounts && (Boolean) row.get('IsPersonAccount');
            for (String f : info.copyFields) {
                String lf = f.toLowerCase();
                Object v = row.get(f);
                Boolean isParent = f == n.parentField;
                // The copy goes under the copy of the parent the record had in the plan, or nowhere.
                if (isParent && (v == null || !idMap.containsKey((Id) v) ||
                                 (r.parentOf.containsKey(unit.sourceId) && r.parentOf.get(unit.sourceId) != (Id) v))) {
                    throw new CloneException('The source record ' + unit.sourceId + ' (' + label(n) + ') was moved to another parent, or lost its parent, after the plan was made. ' +
                        'Its copy would not have landed where the plan showed it.');
                }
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
                            d.copy = unit.copy;
                            ctx.deferred.add(d);
                            continue;
                        }
                        ctx.warnOnce(key + '.' + lf, info.name + ' > ' + f + ' is required and points at a record that is copied later, so the copies keep pointing at the original record.');
                    }
                    if (key == 'order' && lf == 'contractid' && DeepClonePlan.losesContract(r, row)) { continue; }
                    if (lf == 'ownerid' && inactiveOwners.contains(ref)) {
                        c.put(f, UserInfo.getUserId());
                        ctx.warnOnce('owner', 'Some source records are owned by inactive users. Their copies are owned by you.');
                        continue;
                    }
                    c.put(f, ref);
                    continue;
                }
                c.put(f, dates != null && dates.contains(lf) ? r.dateShift.move(v) : v);
            }
            for (String lf : sets.keySet()) {
                Schema.DescribeFieldResult fd = info.settable.get(lf);
                if (fd.getName() == n.parentField) { continue; }
                c.put(fd.getName(), DeepClonePlan.convert(fd, sets.get(lf), row.get(fd.getName())));
            }
            if (draftOnly && row.get('StatusCode') != 'Draft') { c.put('Status', draftStatus(key)); }
            fresh.add(c);
        }

        // ---- save through the normal user-mode path -----------------------------------------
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
            ctx.idMaps[units[i].copy].put(units[i].sourceId, fresh[i].Id);
            res.createdIds.add(fresh[i].Id);
            if (n.depth == 0) { res.rootIds.add(fresh[i].Id); }
        }
        if (emails) { dropNewTasks(units, rows, fresh); }
        addNeverCheck(ctx, n, info, rules, units, rows);
        if (!res.counts.containsKey(n.objectName)) {
            res.counts.put(n.objectName, 0);
            res.objectOrder.add(n.objectName);
        }
        res.counts.put(n.objectName, res.counts.get(n.objectName) + fresh.size());
    }

    /**
     * Salesforce gives every email that is saved a task of its own, also the copy of an email that has none.
     * Where the source email has a task, the plan leaves that task out and this new one stands for it
     * (DeepClonePlan.dropTasksOfEmails). Where the source email has none, the new task is deleted again, so
     * that the copy has the tasks of its source and no more. The email stays, as the source's email did.
     */
    private static void dropNewTasks(List<Unit> units, Map<Id, SObject> rows, List<SObject> fresh) {
        Set<Id> bare = new Set<Id>();
        for (Integer i = 0; i < units.size(); i++) {
            if (rows.get(units[i].sourceId).get('ActivityId') == null) { bare.add(fresh[i].Id); }
        }
        if (!bare.isEmpty()) { new Counter().deleteTasksOf(bare); }
    }

    /**
     * Before a list is copied under new records, it must still be empty there. What Salesforce or the org's
     * automation made in it when the parents were saved would otherwise be doubled: the automation's records
     * and the copies of the source's.
     *
     * Not counted: what this clone made itself (the copies of an earlier part, or of another path of the
     * plan that leads to the same parents), the rows the plan never copies (a contact's own link to its
     * account, the contact of a person account), and what hangs under the existing record that children are
     * copied into. Counted without sharing: whether a record exists does not depend on who may see it.
     *
     * Only what exists at this moment can be seen. Automation that makes its records later, after the
     * transaction, is not caught.
     */
    private static void requireEmptyList(Context ctx, DeepClonePlan.Node n, List<Unit> units, DeepClonePlan.ObjInfo info) {
        if (n.depth == 0 || n.accepted == true) { return; }
        DeepClonePlan.Resolved r = ctx.r;
        Set<Id> parents = new Set<Id>();
        for (Unit u : units) {
            Id parent = ctx.idMaps[u.copy].get(r.parentOf.get(u.sourceId));
            if (parent != null && parent != r.targetParentId) { parents.add(parent); }
        }
        if (parents.isEmpty()) { return; }
        Set<Id> ours = new Set<Id>();
        Set<Id> emails = new Set<Id>();
        for (Map<Id, Id> made : ctx.idMaps) {
            for (Id copyId : made.values()) {
                Schema.SObjectType t = copyId.getSObjectType();
                if (t == info.token) { ours.add(copyId); }
                if (t == EmailMessage.SObjectType) { emails.add(copyId); }
            }
        }
        Counter counter = new Counter();
        Integer found;
        try {
            // Salesforce makes the task of a copied email by itself, and the plan left the source's task out for it.
            if (n.objectName == 'Task' && !emails.isEmpty()) { ours.addAll(counter.tasksOf(emails)); }
            found = counter.others(n, parents, ours, DeepClonePlan.quirkFilter(n.objectName, info));
        } catch (QueryException e) {
            ctx.warnOnce('automation.' + n.path, 'Whether automation had already made records in ' + label(n) + ' could not be checked: ' + e.getMessage());
            return;
        }
        if (found == 0) { return; }
        throw new CloneException('When the new records were saved, Salesforce or the automation in this org made ' +
            (found > MOST_FOUND ? 'more than ' + MOST_FOUND : String.valueOf(found)) + ' ' + n.objectName + (found == 1 ? ' record' : ' records') +
            ' of its own in "' + label(n) + '", a list this plan copies. Copying the list on top would double it, so the clone stopped. ' +
            'Preview again and either leave "' + label(n) + '" out, so that the copy keeps what the automation makes, ' +
            'or name it in acceptAutomation to copy the source records in addition.');
    }

    /** The fields of this level that an admin rule leaves out and that Salesforce could fill in again. */
    public static Set<String> neverFields(DeepClonePlan.Resolved r, DeepClonePlan.Node n) {
        DeepClonePlan.ObjInfo info = DeepClonePlan.info(n.objectName);
        return neverFields(r, n, info, rulesFor(r, n, info));
    }

    private static Set<String> neverFields(DeepClonePlan.Resolved r, DeepClonePlan.Node n, DeepClonePlan.ObjInfo info, Rules rules) {
        Set<String> out = new Set<String>();
        Set<String> never = r.neverByObject.get(n.objectName.toLowerCase());
        if (never == null) { return out; }
        Set<String> copied = new Set<String>(info.copyFields);
        for (String f : never) {
            String name = info.settable.get(f).getName();
            if (copied.contains(name) && name != n.parentField && !rules.sets.containsKey(f) && !rules.dropped.contains(f) &&
                !DeepClonePlan.hasDefault(info.settable.get(f))) { out.add(name); }
        }
        return out;
    }

    private static void addNeverCheck(Context ctx, DeepClonePlan.Node n, DeepClonePlan.ObjInfo info, Rules rules, List<Unit> units, Map<Id, SObject> rows) {
        NeverCheck check = new NeverCheck();
        check.objectName = n.objectName;
        check.fields.addAll(neverFields(ctx.r, n, info, rules));
        if (check.fields.isEmpty()) { return; }
        for (Unit u : units) { check.sourceByCopy.put(ctx.idMaps[u.copy].get(u.sourceId), rows.get(u.sourceId)); }
        ctx.checks.add(check);
    }

    /**
     * Background only, after saveUnits and in the same transaction: sets the lookups that waited for a copy
     * which exists by now. Returns what still waits, for a copy that a later part makes: field -> the new
     * records whose lookup it is.
     */
    public static Map<String, Set<Id>> linkNow(Context ctx) {
        linkDeferred(ctx);
        Map<String, Set<Id>> waiting = new Map<String, Set<Id>>();
        for (Deferred d : ctx.deferred) {
            if (!waiting.containsKey(d.field)) { waiting.put(d.field, new Set<Id>()); }
            waiting.get(d.field).add(d.rec.Id);
        }
        return waiting;
    }

    /**
     * Background only, once all records exist: sets the lookups that were still waiting (Unit.waits), and
     * returns the blocked fields whose value came back. run() links from memory instead.
     *
     * Only a copy that waits is touched, and it gets what a clone in one go would have given it: the copy
     * of the record its source points at. Which record that was is not kept, so the source is read again:
     * the copy gets what the source says now, the same record when that lies outside the clone, or nothing
     * when the source has no such link any more. Whatever was put on the waiting lookup in the meantime is
     * replaced.
     */
    public static Set<String> finishUnits(Context ctx, DeepClonePlan.Node n, List<Unit> units) {
        DeepClonePlan.ObjInfo info = DeepClonePlan.info(n.objectName);
        Set<String> waiting = new Set<String>();
        for (Unit u : units) { waiting.addAll(u.waits); }
        Set<String> fields = neverFields(ctx.r, n);
        fields.add('Id');
        fields.addAll(waiting);
        Boolean contracts = n.objectName == 'Order' && waiting.contains('ContractId');
        if (contracts) { fields.add('AccountId'); }
        Boolean checkEdits = ctx.startedAt != null && DeepClonePlan.hasStamp(info);
        if (checkEdits) { fields.add('LastModifiedDate'); }
        Map<Id, SObject> rows = readByIds(n.objectName, fields, units, null);
        // Copies whose waiting lookup ends empty.
        Map<Id, SObject> emptied = new Map<Id, SObject>();
        for (Unit u : units) {
            SObject row = rows.get(u.sourceId);
            if (row == null) {
                if (u.waits.isEmpty()) { continue; }
                // Without it there is no telling where the link should point: an incomplete copy must not end as done.
                throw new CloneException('The source record ' + u.sourceId + ' (' + label(n) + ') was deleted, or you lost access to it, while the clone was running. ' +
                    'The links of its copy could not be set.');
            }
            if (checkEdits && (Datetime) row.get('LastModifiedDate') > ctx.startedAt) { warnAboutEdits(ctx, info); }
            Id copyId = ctx.idMaps[u.copy].get(u.sourceId);
            for (String f : u.waits) {
                Id ref = (Id) row.get(f);
                // The source has no such link any more, or it is an order, which keeps no contract of another
                // account (here as in saveUnits). Then the copy has none either.
                if (ref == null || (contracts && f == 'ContractId' && DeepClonePlan.losesContract(ctx.r, row))) {
                    if (!emptied.containsKey(copyId)) { emptied.put(copyId, info.token.newSObject(copyId)); }
                    emptied.get(copyId).put(f, null);
                    continue;
                }
                Deferred d = new Deferred();
                d.rec = info.token.newSObject(copyId);
                d.field = f;
                d.sourceRef = ref;
                d.copy = u.copy;
                ctx.deferred.add(d);
            }
        }
        if (!emptied.isEmpty()) { saveLinks(n.objectName, waiting, emptied.values()); }
        linkDeferred(ctx);
        if (!ctx.deferred.isEmpty()) {
            throw new CloneException('A lookup of ' + label(n) + ' (' + ctx.deferred[0].field + ') points at a record of this clone that has no copy. The links could not be set.');
        }
        List<Unit> found = new List<Unit>();
        for (Unit u : units) { if (rows.containsKey(u.sourceId)) { found.add(u); } }
        addNeverCheck(ctx, n, info, rulesFor(ctx.r, n, info), found, rows);
        return checkNever(ctx);
    }

    private static void warnAboutEdits(Context ctx, DeepClonePlan.ObjInfo info) {
        ctx.warnOnce('edited.' + info.name.toLowerCase(), 'Some ' + info.name + ' source records were edited while the clone was running. ' +
            'Each copy has the values its source had at the moment it was copied, which can be newer than what the plan showed.');
    }

    /**
     * Salesforce or automation can work a blocked value out again (an amount from its line items,
     * a probability from its stage). The clone cannot prevent that, so it says so.
     */
    private static Set<String> checkNever(Context ctx) {
        Set<String> back = new Set<String>();
        for (NeverCheck check : ctx.checks) {
            if (Limits.getQueries() >= Limits.getLimitQueries() - 2) {
                ctx.res.warnings.add('There was no room left to check whether Salesforce filled in values that an admin rule never copies.');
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
        return back;
    }

    public static void warnAboutReturned(Set<String> back, Result res) {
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

    /**
     * Second pass: lookups between records of the tree whose target did not exist at insert. What can be
     * set now is set, the rest stays on the list. A record outside the tree is its own "copy".
     */
    private static void linkDeferred(Context ctx) {
        Map<Id, SObject> byId = new Map<Id, SObject>();
        List<Deferred> rest = new List<Deferred>();
        for (Deferred d : ctx.deferred) {
            Id newRef = ctx.idMaps[d.copy].get(d.sourceRef);
            if (newRef == null && !ctx.r.allSourceIds.contains(d.sourceRef)) { newRef = d.sourceRef; }
            if (newRef == null || d.rec.Id == null) {
                rest.add(d);
                continue;
            }
            SObject u = byId.get(d.rec.Id);
            if (u == null) {
                u = d.rec.getSObjectType().newSObject(d.rec.Id);
                byId.put(d.rec.Id, u);
            }
            u.put(d.field, newRef);
        }
        ctx.deferred = rest;
        Map<String, List<SObject>> byType = new Map<String, List<SObject>>();
        for (SObject u : byId.values()) {
            String t = String.valueOf(u.getSObjectType());
            if (!byType.containsKey(t)) { byType.put(t, new List<SObject>()); }
            byType.get(t).add(u);
        }
        for (String t : byType.keySet()) { saveLinks(t, new Set<String>(), byType.get(t)); }
    }

    /** Saves lookups of copies and reads them back. emptied: the lookups that some of these copies lose. */
    private static void saveLinks(String objectName, Set<String> emptied, List<SObject> changes) {
        try {
            Database.update(changes, true, AccessLevel.USER_MODE);
        } catch (DmlException e) {
            throw new CloneException(linkError(objectName, e));
        }
        requireLinks(objectName, emptied, changes);
    }

    /**
     * A link the clone has just set, or taken off, must be so on the record. Automation can change a record
     * while it is saved, without an error, and the copy would then differ from its source without a word.
     */
    @TestVisible
    private static void requireLinks(String objectName, Set<String> emptied, List<SObject> changes) {
        Set<Id> ids = new Set<Id>();
        Set<String> fields = new Set<String>{ 'Id' };
        fields.addAll(emptied);
        for (SObject change : changes) {
            ids.add(change.Id);
            fields.addAll(change.getPopulatedFieldsAsMap().keySet());
        }
        Map<Id, SObject> saved = new Map<Id, SObject>(Database.queryWithBinds(
            'SELECT ' + String.join(new List<String>(fields), ', ') + ' FROM ' + objectName + ' WHERE Id IN :ids',
            new Map<String, Object>{ 'ids' => ids }, AccessLevel.USER_MODE));
        for (SObject change : changes) {
            SObject now = saved.get(change.Id);
            if (now == null) {
                throw new CloneException('The copy ' + change.Id + ' (' + objectName + ') could not be read again after its links were set: ' +
                    'it was deleted, or you lost access to it, when it was saved. The copy would not be complete.');
            }
            for (String f : fields) {
                if (!change.isSet(f) || (Id) now.get(f) == (Id) change.get(f)) { continue; }
                throw new CloneException('The copies of ' + objectName + ' were created and linked to each other, but ' + objectName + ' > ' + f +
                    ' of the copy ' + change.Id + ' is not what the clone had just set: automation in this org changed it when the copy was saved. ' +
                    'The copy would not have the links its source has. To clone without this link, ask for a plan that leaves ' + objectName + ' > ' + f + ' empty.');
            }
        }
    }

    /** Whether a record exists does not depend on who may see it. */
    private without sharing class Counter {
        private Integer count(String objectName, List<Id> ids) {
            return Database.countQueryWithBinds('SELECT COUNT() FROM ' + objectName + ' WHERE Id IN :ids',
                new Map<String, Object>{ 'ids' => ids }, AccessLevel.SYSTEM_MODE);
        }

        /** The records of a list under these parents that this clone did not make. Counts up to MOST_FOUND and one more. */
        private Integer others(DeepClonePlan.Node n, Set<Id> parents, Set<Id> ours, String quirk) {
            return Database.countQueryWithBinds('SELECT COUNT() FROM ' + n.objectName + ' WHERE ' + n.parentField + ' IN :parents' +
                (ours.isEmpty() ? '' : ' AND Id NOT IN :ours') + (quirk == null ? '' : ' AND ' + quirk) + ' LIMIT ' + (MOST_FOUND + 1),
                new Map<String, Object>{ 'parents' => parents, 'ours' => ours }, AccessLevel.SYSTEM_MODE);
        }

        private Set<Id> tasksOf(Set<Id> emails) {
            Set<Id> out = new Set<Id>();
            for (EmailMessage m : [SELECT ActivityId FROM EmailMessage WHERE Id IN :emails AND ActivityId != null WITH SYSTEM_MODE]) { out.add(m.ActivityId); }
            return out;
        }

        /** The tasks Salesforce made for these emails are its own records: that they leave does not depend on the user's rights. */
        private void deleteTasksOf(Set<Id> emails) {
            List<Id> tasks = new List<Id>(tasksOf(emails));
            if (!tasks.isEmpty()) { Database.delete(tasks, true, AccessLevel.SYSTEM_MODE); }
        }
    }

    /**
     * Done means that every record the job lists exists. Automation can delete a copy while the clone runs,
     * and in the background the copies can be seen, and deleted, for minutes before the job ends. So they
     * are counted before a job says done. One that is missing makes the clone fail, and the rest is taken back.
     */
    public static void requireAll(List<Id> created) {
        Map<String, List<Id>> byObject = new Map<String, List<Id>>();
        for (Id recordId : created) {
            String name = String.valueOf(recordId.getSObjectType());
            if (!byObject.containsKey(name)) { byObject.put(name, new List<Id>()); }
            byObject.get(name).add(recordId);
        }
        if (Limits.getQueries() + byObject.size() > Limits.getLimitQueries()) {
            throw new CloneException('The clone, together with the automation it started, reached the Salesforce query limit.');
        }
        Counter counter = new Counter();
        for (String name : byObject.keySet()) {
            List<Id> ids = byObject.get(name);
            Integer missing = ids.size() - counter.count(name, ids);
            if (missing > 0) {
                throw new CloneException(missing + ' of the ' + ids.size() + ' ' + name + ' records this clone had made no longer exist: ' +
                    'someone, or automation, deleted them before the clone was finished. The copy would not be complete.');
            }
        }
    }

    /**
     * With the kind of error in front, as for a failed insert: the background waits and tries again when
     * it reads UNABLE_TO_LOCK_ROW, and the text Salesforce gives for a lock does not always say so.
     */
    @TestVisible
    private static String linkError(String objectName, DmlException e) {
        return 'The copies of ' + objectName + ' were created, but linking them to each other failed. ' + e.getDmlType(0) + ': ' + e.getDmlMessage(0);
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
        return 'Saving ' + n.objectName + ' records (' + label(n) + ') failed. ' +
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
