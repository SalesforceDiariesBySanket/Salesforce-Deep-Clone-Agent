/**
 * Copies a large clone job in the background, one part per transaction, so each part has the
 * Salesforce limits for itself.
 *
 * Everything it needs is on the job record: Work__c lists the source records, Created_Ids__c the
 * records made so far, in the same order. Both are saved in the same transaction as the records, so
 * whatever happens, the job knows what exists and the next part continues there.
 *
 *   Running: make the records, level by level, then link records that point at each other.
 *   Undoing: the job failed for good. Delete what was made, newest first. Then the job is Failed, or
 *            CleanupNeeded when some of those records could not be deleted.
 *
 * One chain of parts works on a job, and Chain__c names it. A part of any other chain does nothing, so
 * a job that is continued after it stopped is never copied twice. The next part is started by the
 * finalizer, which leaves the part's own queueable slot to the org's automation.
 *
 * A part that breaks a Salesforce limit is tried again with a quarter of the records, down to one; the
 * smaller size holds for that level only. A part that cannot get a row someone else is saving waits a
 * minute. Five parts in a row that save nothing, and the job gives up.
 *
 * A job is finished by the version that started it. One whose notes an earlier version wrote is taken
 * back, with that as the reason, because its notes do not say what this version needs to know.
 */
public with sharing class DeepCloneBackground implements Queueable, Finalizer {

    /** What fits in the long text fields of one job. */
    public static final Integer MAX_RECORDS = 5000;
    /** One trigger batch. A test makes it smaller, to copy a few records in several parts. */
    @TestVisible private static Integer fullPart = 200;
    public static final String TOO_LARGE = 'This plan has too many records and lists to keep track of in one clone job. ' +
        'Narrow it with excludeChildren or childFilters, or clone in two steps with targetParent.';
    /** Work__c holds 131,072 characters. The rest is room for warnings and for the lookups that wait. */
    private static final Integer MAX_WORK = 115000;
    /** Salesforce lets a finalizer start a failed job again five times in a row. The fifth start is the undo. */
    private static final Integer MAX_FAILS = 5;
    private static final String LOCK_ERROR = 'UNABLE_TO_LOCK_ROW: a record this part needs was being saved by someone else.';
    /** Warnings are kept on the job while it runs. Few and short, so that they cannot use up its room. */
    private static final Integer MAX_WARNINGS = 20;
    private static final String LEFT_OVER = 'Records it had made that could NOT be deleted and still exist: ';
    /** How this version writes the notes of a running job (Work). */
    private static final Integer FORMAT = 2;
    private static final String HEX = '0123456789abcdef';
    /** A test cannot hold a row that another transaction wants, so it says that the job cannot be locked. */
    @TestVisible private static Boolean lockFails = false;

    @TestVisible
    private class Work {
        /** Set when a job starts. No initial value: notes that were written without it must read as empty. */
        public Integer format;
        public List<DeepClonePlan.Node> nodes;
        public Datetime startedAt;
        public List<String> warnings = new List<String>();
        /**
         * Lookups to point at the copies once all records exist. Level number + '.' + field -> the records of
         * that level whose lookup waits, see mark(). Only these are linked at the end.
         */
        public Map<String, String> waits = new Map<String, String>();
        /** how many units have been looked at in that last pass */
        public Integer finished = 0;
        /** blocked fields whose value Salesforce filled in again */
        public Set<String> returned = new Set<String>();
        /** records an undo could not delete, why, and how many there were after the round before */
        public List<Id> left = new List<Id>();
        public String reason;
        public Integer leftBefore;
    }

    private Id jobId;
    private String chain;
    /** How many records one part takes, and the level that size was found for. */
    @TestVisible private Integer part;
    @TestVisible private String scope;
    /** Parts in a row that saved nothing. */
    @TestVisible private Integer fails = 0;
    /** A part that could not get its rows: it saved nothing and simply runs again. */
    @TestVisible private Boolean locked = false;

    @TestVisible
    private DeepCloneBackground(Id jobId, String chain, Integer part, String scope) {
        this.jobId = jobId;
        this.chain = chain;
        this.part = part;
        this.scope = scope;
    }

    // ---- start and continue -----------------------------------------------------------------

    /** The undo keeps its notes in the same field, so the list of source records has to leave room. */
    public static Boolean fits(DeepClonePlan.Resolved r) {
        return JSON.serialize(r.nodes).length() <= MAX_WORK;
    }

    public static void start(Clone_Job__c job, DeepClonePlan.Request p, DeepClonePlan.Resolved r) {
        if (!fits(r)) { throw new DeepCloneEngine.CloneException(TOO_LARGE); }
        Work w = new Work();
        w.format = FORMAT;
        w.nodes = r.nodes;
        w.startedAt = Datetime.now();
        job.Plan__c = JSON.serialize(p);
        job.Work__c = JSON.serialize(w);
        job.Created_Ids__c = null;
        job.Status__c = 'Running';
        job.Chain__c = newChain();
        job.Result__c = progress(job.Name, 0, r.total * r.copies);
        update as system job;
        System.enqueueJob(new DeepCloneBackground(job.Id, job.Chain__c, fullPart, null));
    }

    /**
     * A chain can end before its job does: an admin aborts it, or Salesforce refuses to start a failed
     * part yet again. Stopped__c shows that. The job goes on only when its user asks, with a new chain,
     * so a part of the old chain that turns up late finds a job that is no longer its own.
     *
     * A job whose undo left records behind (CleanupNeeded) is continued the same way: the undo tries those
     * records once more. What someone deleted by hand in the meantime counts as gone, so the job can close.
     */
    public static Boolean resume(Clone_Job__c job) {
        Boolean cleanup = job.Status__c == 'CleanupNeeded';
        if (!cleanup && job.Stopped__c != true) { return false; }
        Clone_Job__c change = new Clone_Job__c(Id = job.Id, Chain__c = newChain());
        if (cleanup) {
            String error = job.Error__c == null ? '' : job.Error__c.substringBefore('\n' + LEFT_OVER);
            change.Status__c = 'Undoing';
            change.Error__c = error;
            change.Work__c = JSON.serialize(new Work());
            change.Result__c = undoing(job.Name, null, error);
        }
        update as system change;
        System.enqueueJob(new DeepCloneBackground(job.Id, change.Chain__c, fullPart, null));
        return true;
    }

    private static String newChain() {
        return EncodingUtil.convertToHex(Crypto.generateAesKey(128));
    }

    // ---- the chain --------------------------------------------------------------------------

    public void execute(QueueableContext context) {
        // The finalizer is the object that does the work. What it learns in a part that then breaks a
        // limit (which level, which size) is still there when it decides how to go on.
        DeepCloneBackground worker = new DeepCloneBackground(jobId, chain, part, scope);
        worker.fails = fails;
        System.attachFinalizer(worker);
        worker.doPart();
    }

    public void execute(FinalizerContext context) {
        afterPart(context.getResult() == ParentJobResult.SUCCESS ? null : context.getException().getMessage());
    }

    /** A part that failed has saved nothing. Smaller parts help against limits, waiting helps against locks. */
    @TestVisible
    private DeepCloneBackground afterPart(String error) {
        if (error == null && locked) { error = LOCK_ERROR; }
        DeepCloneBackground next = new DeepCloneBackground(jobId, chain, part, scope);
        if (error != null) {
            next.fails = fails + 1;
            if (next.fails >= MAX_FAILS || (isLimit(error) && part == 1)) {
                // The count starts again only when the job says that it is being undone. Until then the
                // decision stands, and the next part that saves nothing gives up at once.
                if (giveUp(error)) { next.fails = 0; }
            } else if (isLimit(error)) {
                next.part = Math.max(1, part / 4);
            }
        }
        if (ourJob(false) == null) { return null; }
        // A test runs the parts itself: Apex tests do not run a chain.
        if (!Test.isRunningTest()) {
            try {
                System.enqueueJob(next, error != null && !isLimit(error) ? 1 : 0);
            } catch (Exception e) {
                stop();
            }
        }
        return next;
    }

    public static Boolean isLimit(String message) {
        return Pattern.compile('(?i)LimitException|Too many (SOQL|DML|query|queueable|future|SOSL)|CPU time limit|heap size|Salesforce query limit').matcher(message).find();
    }

    private static Boolean isLock(String message) {
        return message.contains('UNABLE_TO_LOCK_ROW');
    }

    /** The job, when it is unfinished and this chain is still the one that works on it. */
    private Clone_Job__c ourJob(Boolean forUpdate) {
        if (forUpdate && lockFails) { throw new QueryException('UNABLE_TO_LOCK_ROW'); }
        String q = 'SELECT Id, Name, Status__c, Plan__c, Work__c, Created_Ids__c, Error__c, Record_Count__c FROM Clone_Job__c ' +
            'WHERE Id = :jobId AND Chain__c = :chain AND Status__c IN (\'Running\', \'Undoing\')' + (forUpdate ? ' FOR UPDATE' : '');
        List<Clone_Job__c> jobs = Database.queryWithBinds(q, new Map<String, Object>{ 'jobId' => jobId, 'chain' => chain }, AccessLevel.SYSTEM_MODE);
        return jobs.isEmpty() ? null : jobs[0];
    }

    @TestVisible
    private void doPart() {
        Clone_Job__c job;
        try {
            job = ourJob(true);
        } catch (QueryException e) {
            locked = true;
            return;
        }
        if (job == null) { return; }
        Savepoint sp = Database.setSavepoint();
        try {
            if (job.Status__c == 'Undoing') { undoPart(job); } else { copyPart(job); }
        } catch (Exception e) {
            String message = e.getMessage();
            // The finalizer makes the part smaller. Throwing takes back everything this part did.
            if (isLimit(message)) { throw e; }
            Database.rollback(sp);
            if (isLock(message)) {
                locked = true;
            } else if (job.Status__c == 'Undoing') {
                throw e;
            } else {
                // Nobody can act on "null object" alone: an unexpected error also says where it happened.
                startUndo(job, message + (e instanceof DeepCloneEngine.CloneException ? '' : ' (' + e.getStackTraceString() + ')'));
            }
        }
    }

    /** The size that worked for one level says nothing about the next: another object, other automation. */
    private void fitPart(String scopeNow) {
        if (scope != scopeNow) {
            scope = scopeNow;
            part = fullPart;
        }
    }

    /** Nothing works on the job any more. It shows as stopped at once, and its user is told. */
    @TestVisible
    private void stop() {
        Clone_Job__c job = ourJob(false);
        if (job == null) { return; }
        update as system new Clone_Job__c(Id = job.Id, Chain__c = null);
        tell(job.Id, 'Deep clone stopped', job.Name + ' has stopped before it was finished. Ask the Deep Clone Agent to continue clone job ' + job.Name + '.');
    }

    // ---- copy -------------------------------------------------------------------------------

    private void copyPart(Clone_Job__c job) {
        Work w = (Work) JSON.deserialize(job.Work__c, Work.class);
        if (w.format != FORMAT) {
            throw new DeepCloneEngine.CloneException('This clone job was started with an earlier version of Deep Clone, and this version cannot finish it. ' +
                'Preview the clone again and run the new plan.');
        }
        DeepClonePlan.Request p = (DeepClonePlan.Request) JSON.deserialize(job.Plan__c, DeepClonePlan.Request.class);
        // What an admin forbids while a job runs holds for the rest of it. The records made before
        // cannot be made to fit the new rule, so the whole job is taken back.
        String rules = p.neverCopyObjects + '|' + p.neverCopyFields;
        DeepClonePlan.loadRules(p);
        if (rules != p.neverCopyObjects + '|' + p.neverCopyFields) {
            throw new DeepCloneEngine.CloneException('An admin changed the rules for what may be copied while this clone was running. Preview again to clone with the new rules.');
        }
        DeepClonePlan.Resolved r = DeepClonePlan.restore(p, w.nodes);
        if (!r.errors.isEmpty()) { throw new DeepCloneEngine.CloneException('The plan is no longer valid: ' + String.join(r.errors, ' | ')); }
        List<Id> created = ids(job.Created_Ids__c);
        DeepCloneEngine.Context ctx = new DeepCloneEngine.Context(r);
        ctx.startedAt = w.startedAt;

        Integer total = r.total * r.copies;
        Boolean copying = created.size() < total;
        Integer position = 0;
        Integer level = -1;
        List<DeepCloneEngine.Unit> units = new List<DeepCloneEngine.Unit>();
        // Where in its level each of these units stands, and which groups of the level's source records
        // this part takes from, see Node.links.
        List<Integer> places = new List<Integer>();
        Set<Integer> groups = new Set<Integer>();
        for (Integer n = 0; n < w.nodes.size(); n++) {
            DeepClonePlan.Node node = w.nodes[n];
            if (node.depth == 0 && r.targetParentId != null) { continue; }
            Integer first = position;
            // Once all records exist, the last pass looks at the records whose lookups wait, and at every
            // record of a level where an admin rule leaves a field out.
            Map<String, String> waits = copying ? null : waitsOf(w, n);
            Boolean everyUnit = copying || !DeepCloneEngine.neverFields(r, node).isEmpty();
            for (Integer copy = 0; copy < r.copies; copy++) {
                for (Integer s = 0; s < node.sourceIds.size(); s++) {
                    Id sourceId = node.sourceIds[s];
                    if (position < created.size()) { ctx.idMaps[copy].put(sourceId, created[position]); }
                    // The next piece of work: up to one part of records, all of one level.
                    if (position >= (copying ? created.size() : w.finished) && (level == -1 || (level == n && units.size() < part))) {
                        DeepCloneEngine.Unit unit = new DeepCloneEngine.Unit(copy, sourceId);
                        if (!copying) {
                            for (String f : waits.keySet()) { if (isMarked(waits.get(f), position - first)) { unit.waits.add(f); } }
                            w.finished = position + 1;
                        }
                        if (everyUnit || !unit.waits.isEmpty()) {
                            if (level == -1) {
                                level = n;
                                fitPart((copying ? 'copy.' : 'link.') + n);
                            }
                            units.add(unit);
                            places.add(position - first);
                            groups.add(s / DeepClonePlan.LINK_GROUP);
                        }
                    }
                    position++;
                }
            }
        }

        if (copying) {
            // The plan is minutes old by now: the records of this part must still be where it found them.
            DeepCloneEngine.checkUnchanged(ctx, w.nodes[level], groups);
            DeepCloneEngine.saveUnits(ctx, w.nodes[level], units);
            Map<Id, Integer> placeOf = new Map<Id, Integer>();
            for (Integer i = 0; i < units.size(); i++) { placeOf.put(ctx.res.createdIds[i], places[i]); }
            created.addAll(ctx.res.createdIds);
            // A lookup to a record that a later part copies waits, and the job notes whose lookup it is.
            Map<String, Set<Id>> waiting = DeepCloneEngine.linkNow(ctx);
            for (String f : waiting.keySet()) {
                String key = level + '.' + f;
                for (Id copyId : waiting.get(f)) { w.waits.put(key, mark(w.waits.get(key), placeOf.get(copyId))); }
            }
        } else if (level != -1) {
            w.returned.addAll(DeepCloneEngine.finishUnits(ctx, w.nodes[level], units));
        } else {
            finish(job, w, r, created);
            return;
        }
        for (String text : ctx.res.warnings) {
            String note = text.abbreviate(300);
            if (w.warnings.contains(note) || w.warnings.size() > MAX_WARNINGS) { continue; }
            w.warnings.add(w.warnings.size() < MAX_WARNINGS ? note : 'There were more warnings than a clone job can keep. The rest was left out.');
        }
        job.Created_Ids__c = String.join(created, ',');
        job.Work__c = JSON.serialize(w);
        if (job.Work__c.length() > 131072) { throw new DeepCloneEngine.CloneException(TOO_LARGE); }
        job.Result__c = progress(job.Name, created.size(), total);
        update as system job;
    }

    /** The lookups of one level that wait: field -> the marks of the records it waits on. */
    private static Map<String, String> waitsOf(Work w, Integer level) {
        Map<String, String> out = new Map<String, String>();
        for (String key : w.waits.keySet()) {
            if (key.startsWith(level + '.')) { out.put(key.substringAfter('.'), w.waits.get(key)); }
        }
        return out;
    }

    /**
     * Marks say which records of a level wait: one bit for each, in the order of the level, written in hex.
     * Five thousand records take 1,250 characters, so the marks of a job always fit on it.
     */
    @TestVisible
    private static String mark(String marks, Integer i) {
        String row = marks == null ? '' : marks;
        Integer at = i / 4;
        if (row.length() <= at) { row = row.rightPad(at + 1, '0'); }
        Integer digit = HEX.indexOf(row.substring(at, at + 1)) | (1 << Math.mod(i, 4));
        return row.left(at) + HEX.substring(digit, digit + 1) + row.substring(at + 1);
    }

    @TestVisible
    private static Boolean isMarked(String marks, Integer i) {
        Integer at = i / 4;
        return marks != null && marks.length() > at && (HEX.indexOf(marks.substring(at, at + 1)) & (1 << Math.mod(i, 4))) != 0;
    }

    private static void finish(Clone_Job__c job, Work w, DeepClonePlan.Resolved r, List<Id> created) {
        // The copies could be seen while the job ran. One that was deleted in the meantime ends the job as failed.
        DeepCloneEngine.requireAll(created);
        DeepCloneEngine.Result res = new DeepCloneEngine.Result();
        res.createdIds = created;
        res.warnings = w.warnings;
        DeepCloneEngine.warnAboutReturned(w.returned, res);
        // Children copied into an existing record: that record is not new, so the job has no new top record.
        if (r.targetParentId == null) {
            for (Integer c = 0; c < r.copies; c++) { res.rootIds.add(created[c]); }
        }
        for (Id recordId : created) {
            String name = String.valueOf(recordId.getSObjectType());
            if (!res.counts.containsKey(name)) {
                res.counts.put(name, 0);
                res.objectOrder.add(name);
            }
            res.counts.put(name, res.counts.get(name) + 1);
        }
        job.Status__c = 'Done';
        job.Chain__c = null;
        job.New_Root_Id__c = res.rootIds.isEmpty() ? null : res.rootIds[0];
        job.Record_Count__c = created.size();
        job.Result__c = DeepCloneRun.resultText(job.Name, r, res).left(32768);
        job.Work__c = null;
        update as system job;
        tell(r.targetParentId != null ? r.targetParentId : res.rootIds[0], 'Deep clone done', job.Name + ': ' + created.size() + ' records were created.');
    }

    // ---- undo -------------------------------------------------------------------------------

    private static void startUndo(Clone_Job__c job, String error) {
        // The list of source records is of no use to an undo, and its room is needed for the undo's own notes.
        update as system new Clone_Job__c(Id = job.Id, Status__c = 'Undoing', Error__c = error.left(30000), Work__c = JSON.serialize(new Work()),
            Result__c = undoing(job.Name, null, error));
    }

    /**
     * Under the job's lock, and only for the chain that is still the job's own. False when the job could
     * not be locked: nothing is recorded then, and the caller must not forget what it decided.
     */
    private Boolean giveUp(String error) {
        Clone_Job__c job;
        try {
            job = ourJob(true);
        } catch (QueryException e) {
            return false;
        }
        if (job == null) { return true; }
        if (job.Status__c == 'Running') {
            startUndo(job, error);
        } else {
            Work w = (Work) JSON.deserialize(job.Work__c, Work.class);
            w.left.addAll(ids(job.Created_Ids__c));
            if (w.reason == null) { w.reason = error.abbreviate(300); }
            fail(job, w);
        }
        return true;
    }

    /**
     * System mode: these are the job's own unfinished records, and a user who may create a record cannot
     * always delete it.
     */
    private void undoPart(Clone_Job__c job) {
        Work w = (Work) JSON.deserialize(job.Work__c, Work.class);
        List<Id> created = ids(job.Created_Ids__c);
        if (!created.isEmpty()) { fitPart('undo.' + created[created.size() - 1].getSObjectType()); }
        List<Id> batch = new List<Id>();
        while (!created.isEmpty() && batch.size() < part &&
               (batch.isEmpty() || batch[0].getSObjectType() == created[created.size() - 1].getSObjectType())) {
            batch.add(created.remove(created.size() - 1));
        }
        List<Database.DeleteResult> results = Database.delete(batch, false, AccessLevel.SYSTEM_MODE);
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) { continue; }
            Database.Error error = results[i].getErrors()[0];
            if (error.getStatusCode() == StatusCode.ENTITY_IS_DELETED) { continue; }
            if (error.getStatusCode() == StatusCode.UNABLE_TO_LOCK_ROW) { throw new DeepCloneEngine.CloneException('UNABLE_TO_LOCK_ROW: ' + error.getMessage()); }
            w.left.add(batch[i]);
            if (w.reason == null) { w.reason = error.getMessage().abbreviate(300); }
        }
        // A contact cannot go while a case points at it. Try what is left once more, as long as that helps.
        if (created.isEmpty() && !w.left.isEmpty() && (w.leftBefore == null || w.left.size() < w.leftBefore)) {
            w.leftBefore = w.left.size();
            w.reason = null;
            while (!w.left.isEmpty()) { created.add(w.left.remove(w.left.size() - 1)); }
        }
        job.Created_Ids__c = String.join(created, ',');
        job.Work__c = JSON.serialize(w);
        if (created.isEmpty()) {
            fail(job, w);
            return;
        }
        job.Result__c = undoing(job.Name, created.size() + w.left.size(), job.Error__c);
        update as system job;
    }

    /** Failed means nothing is left. Records that could not be deleted make it CleanupNeeded, and stay listed. */
    private static void fail(Clone_Job__c job, Work w) {
        Boolean clean = w.left.isEmpty();
        String leftOver = clean ? '' : LEFT_OVER + w.left.size() +
            (w.reason == null ? '' : ' (' + w.reason.abbreviate(300) + ')') + '. Their Ids are on the job, in Created Ids.';
        job.Status__c = clean ? 'Failed' : 'CleanupNeeded';
        job.Chain__c = null;
        job.Error__c = (job.Error__c == null ? '' : job.Error__c.left(32000)) + '\n' + (clean ? 'The records it had made were deleted again.' : leftOver);
        job.Created_Ids__c = clean ? null : String.join(w.left, ',');
        job.Result__c = null;
        job.Work__c = null;
        update as system job;
        tell(job.Id, clean ? 'Deep clone failed' : 'Deep clone failed, cleanup needed', job.Name + ': ' + (leftOver + ' ' + job.Error__c).trim().abbreviate(500));
    }

    // ---- helpers ----------------------------------------------------------------------------

    private static List<Id> ids(String text) {
        List<Id> out = new List<Id>();
        if (String.isNotBlank(text)) { for (String s : text.split(',')) { out.add((Id) s); } }
        return out;
    }

    private static String progress(String name, Integer done, Integer total) {
        return 'Clone job ' + name + ' is being copied in the background and is not done yet: ' + done + ' of ' + total + ' records so far.' +
            (done == total ? ' All records exist; the links between them are being checked and set.' : '');
    }

    private static String undoing(String name, Integer stillThere, String error) {
        return 'Clone job ' + name + ' failed. The records it had made are being deleted again' +
            (stillThere == null ? '' : ': ' + stillThere + ' are still there') + '. Reason: ' + (error == null ? '' : error.left(30000));
    }

    /** The result is on the job in any case, so a notification that cannot be sent is no reason to fail. */
    private static void tell(Id recordId, String title, String body) {
        try {
            Messaging.CustomNotification note = new Messaging.CustomNotification();
            note.setNotificationTypeId([SELECT Id FROM CustomNotificationType WHERE DeveloperName = 'Deep_Clone' WITH SYSTEM_MODE].Id);
            note.setTargetId(recordId);
            note.setTitle(title);
            note.setBody(body);
            note.send(new Set<String>{ UserInfo.getUserId() });
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'No notification for ' + body + ': ' + e.getMessage());
        }
    }
}
