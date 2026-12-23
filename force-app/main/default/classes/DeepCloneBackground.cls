/**
 * Copies a large clone job in the background, one part per transaction, so each part has the
 * Salesforce limits for itself.
 *
 * Everything it needs is on the job record: Work__c lists the source records, Created_Ids__c the
 * records made so far, in the same order. Both are saved in the same transaction as the records, so
 * whatever happens, the job knows what exists and the next part continues there. Starting it twice
 * is harmless: the job is locked while a part runs, and each part takes the next piece of work.
 *
 *   Running: make the records, level by level, then link records that point at each other.
 *   Undoing: a part failed for good. Delete what was made, newest first. Then the job is Failed.
 *
 * A part that breaks a Salesforce limit is tried again with fewer records, down to one. The next part
 * is started by the finalizer, which leaves the part's own queueable slot to the org's automation.
 */
public with sharing class DeepCloneBackground implements Queueable, Finalizer {

    /** What fits in the long text fields of one job. */
    public static final Integer MAX_RECORDS = 5000;
    /** One trigger batch. */
    public static final Integer FULL_PART = 200;
    private static final Integer STUCK_MINUTES = 10;

    @TestVisible
    private class Work {
        public List<DeepClonePlan.Node> nodes;
        public Datetime startedAt;
        public List<String> warnings = new List<String>();
        /** level number + '.' + field: lookups to point at the copies once all records exist */
        public Set<String> waiting = new Set<String>();
        /** how many units have been looked at in that last pass */
        public Integer finished = 0;
        /** blocked fields whose value Salesforce filled in again */
        public Set<String> returned = new Set<String>();
        /** records an undo could not delete, and how many there were after the round before */
        public List<Id> left = new List<Id>();
        public Integer leftBefore;
    }

    private Id jobId;
    @TestVisible private Integer part;
    @TestVisible private Integer tries;

    @TestVisible
    private DeepCloneBackground(Id jobId, Integer part, Integer tries) {
        this.jobId = jobId;
        this.part = part;
        this.tries = tries;
    }

    // ---- start and resume -------------------------------------------------------------------

    public static void start(Clone_Job__c job, DeepClonePlan.Request p, DeepClonePlan.Resolved r) {
        Work w = new Work();
        w.nodes = r.nodes;
        w.startedAt = Datetime.now();
        job.Plan__c = JSON.serialize(p);
        job.Work__c = JSON.serialize(w);
        job.Created_Ids__c = null;
        job.Status__c = 'Running';
        job.Result__c = progress(job.Name, 0, r.total * r.copies);
        update as system job;
        System.enqueueJob(new DeepCloneBackground(job.Id, FULL_PART, 0));
    }

    /** The chain can break, for example when an admin aborts it in Setup. Asking for the job repairs that. */
    public static Boolean resumeIfStuck(Clone_Job__c job) {
        if (job.LastModifiedDate.addMinutes(STUCK_MINUTES) > Datetime.now()) { return false; }
        update as system new Clone_Job__c(Id = job.Id);
        System.enqueueJob(new DeepCloneBackground(job.Id, FULL_PART, 0));
        return true;
    }

    // ---- the chain --------------------------------------------------------------------------

    public void execute(QueueableContext context) {
        System.attachFinalizer(new DeepCloneBackground(jobId, part, tries));
        doPart(jobId, part);
    }

    public void execute(FinalizerContext context) {
        afterPart(context.getResult() == ParentJobResult.SUCCESS ? null : context.getException().getMessage());
    }

    /** A failed part has saved nothing. Smaller parts help against limits, waiting helps against locks. */
    @TestVisible
    private DeepCloneBackground afterPart(String error) {
        DeepCloneBackground next;
        if (error == null) {
            next = new DeepCloneBackground(jobId, part, 0);
        } else if (isLimit(error) && part > 1) {
            next = new DeepCloneBackground(jobId, Math.max(1, part / 4), 0);
        } else if (!isLimit(error) && tries < 3) {
            next = new DeepCloneBackground(jobId, part, tries + 1);
        } else {
            giveUp(jobId, error);
            next = new DeepCloneBackground(jobId, part, 0);
        }
        List<Clone_Job__c> open = [SELECT Id FROM Clone_Job__c WHERE Id = :jobId AND Status__c IN ('Running', 'Undoing') WITH SYSTEM_MODE];
        if (open.isEmpty()) { return null; }
        // A test runs the parts itself: Apex tests do not run a chain.
        if (!Test.isRunningTest()) { System.enqueueJob(next, next.tries > 0 ? 1 : 0); }
        return next;
    }

    public static Boolean isLimit(String message) {
        return Pattern.compile('(?i)LimitException|Too many (SOQL|DML|query|queueable|future|SOSL)|CPU time limit|heap size|Salesforce query limit').matcher(message).find();
    }

    private static Boolean isLock(String message) {
        return message.contains('UNABLE_TO_LOCK_ROW');
    }

    @TestVisible
    private static void doPart(Id jobId, Integer part) {
        List<Clone_Job__c> jobs = [
            SELECT Id, Name, Status__c, Plan__c, Work__c, Created_Ids__c, Error__c, Record_Count__c
            FROM Clone_Job__c WHERE Id = :jobId WITH SYSTEM_MODE FOR UPDATE
        ];
        if (jobs.isEmpty()) { return; }
        Clone_Job__c job = jobs[0];
        if (job.Status__c == 'Undoing') {
            undoPart(job, part);
        } else if (job.Status__c == 'Running') {
            Savepoint sp = Database.setSavepoint();
            try {
                copyPart(job, part);
            } catch (Exception e) {
                if (isLimit(e.getMessage()) || isLock(e.getMessage())) { throw e; }
                Database.rollback(sp);
                // Nobody can act on "null object" alone: an unexpected error also says where it happened.
                startUndo(jobId, job.Name, e.getMessage() + (e instanceof DeepCloneEngine.CloneException ? '' : ' (' + e.getStackTraceString() + ')'));
            }
        }
    }

    // ---- copy -------------------------------------------------------------------------------

    private static void copyPart(Clone_Job__c job, Integer part) {
        Work w = (Work) JSON.deserialize(job.Work__c, Work.class);
        DeepClonePlan.Request p = (DeepClonePlan.Request) JSON.deserialize(job.Plan__c, DeepClonePlan.Request.class);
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
        for (Integer n = 0; n < w.nodes.size(); n++) {
            DeepClonePlan.Node node = w.nodes[n];
            if (node.depth == 0 && r.targetParentId != null) { continue; }
            Boolean wanted = copying || !waitingFields(w, n).isEmpty() || !DeepCloneEngine.neverFields(r, node).isEmpty();
            for (Integer copy = 0; copy < r.copies; copy++) {
                for (Id sourceId : node.sourceIds) {
                    if (position < created.size()) { ctx.idMaps[copy].put(sourceId, created[position]); }
                    // The next piece of work: up to one part of records, all of one level.
                    if (wanted && position >= (copying ? created.size() : w.finished) && units.size() < part && (level == -1 || level == n)) {
                        level = n;
                        units.add(new DeepCloneEngine.Unit(copy, sourceId));
                        if (!copying) { w.finished = position + 1; }
                    }
                    position++;
                }
            }
        }

        if (copying) {
            DeepCloneEngine.saveUnits(ctx, w.nodes[level], units);
            created.addAll(ctx.res.createdIds);
            for (String f : ctx.waitingFields) { w.waiting.add(level + '.' + f); }
        } else if (level != -1) {
            w.returned.addAll(DeepCloneEngine.finishUnits(ctx, w.nodes[level], waitingFields(w, level), units));
        } else {
            finish(job, w, r, created);
            return;
        }
        for (String text : ctx.res.warnings) { if (!w.warnings.contains(text)) { w.warnings.add(text); } }
        job.Created_Ids__c = String.join(created, ',');
        job.Work__c = JSON.serialize(w);
        job.Result__c = progress(job.Name, created.size(), total);
        update as system job;
    }

    private static Set<String> waitingFields(Work w, Integer level) {
        Set<String> out = new Set<String>();
        for (String s : w.waiting) { if (s.startsWith(level + '.')) { out.add(s.substringAfter('.')); } }
        return out;
    }

    private static void finish(Clone_Job__c job, Work w, DeepClonePlan.Resolved r, List<Id> created) {
        DeepCloneEngine.Result res = new DeepCloneEngine.Result();
        res.createdIds = created;
        res.warnings = w.warnings;
        DeepCloneEngine.warnAboutReturned(w.returned, res);
        for (Integer c = 0; c < r.copies; c++) { res.rootIds.add(r.targetParentId != null ? r.targetParentId : created[c]); }
        for (Id recordId : created) {
            String name = String.valueOf(recordId.getSObjectType());
            if (!res.counts.containsKey(name)) {
                res.counts.put(name, 0);
                res.objectOrder.add(name);
            }
            res.counts.put(name, res.counts.get(name) + 1);
        }
        job.Status__c = 'Done';
        job.New_Root_Id__c = res.rootIds[0];
        job.Record_Count__c = created.size();
        job.Result__c = DeepCloneRun.resultText(job.Name, r, res).left(32768);
        job.Work__c = null;
        update as system job;
        tell(job.New_Root_Id__c, 'Deep clone done', job.Name + ': ' + created.size() + ' records were created.');
    }

    // ---- undo -------------------------------------------------------------------------------

    private static void startUndo(Id jobId, String name, String error) {
        update as system new Clone_Job__c(Id = jobId, Status__c = 'Undoing', Error__c = error.left(30000),
            Result__c = 'Clone job ' + name + ' failed. The records it had made are being deleted again. Reason: ' + error.left(30000));
    }

    private static void giveUp(Id jobId, String error) {
        for (Clone_Job__c job : [SELECT Id, Name, Status__c, Work__c, Created_Ids__c, Error__c FROM Clone_Job__c WHERE Id = :jobId WITH SYSTEM_MODE]) {
            if (job.Status__c == 'Running') {
                startUndo(jobId, job.Name, error);
            } else if (job.Status__c == 'Undoing') {
                Work w = (Work) JSON.deserialize(job.Work__c, Work.class);
                w.left.addAll(ids(job.Created_Ids__c));
                fail(job, w);
            }
        }
    }

    /**
     * System mode: these are the job's own unfinished records, and a user who may create a record cannot
     * always delete it.
     */
    private static void undoPart(Clone_Job__c job, Integer part) {
        Work w = (Work) JSON.deserialize(job.Work__c, Work.class);
        List<Id> created = ids(job.Created_Ids__c);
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
        }
        // A contact cannot go while a case points at it. Try what is left once more, as long as that helps.
        if (created.isEmpty() && !w.left.isEmpty() && (w.leftBefore == null || w.left.size() < w.leftBefore)) {
            w.leftBefore = w.left.size();
            while (!w.left.isEmpty()) { created.add(w.left.remove(w.left.size() - 1)); }
        }
        job.Created_Ids__c = String.join(created, ',');
        job.Work__c = JSON.serialize(w);
        if (created.isEmpty()) { fail(job, w); } else { update as system job; }
    }

    private static void fail(Clone_Job__c job, Work w) {
        job.Status__c = 'Failed';
        job.Error__c = job.Error__c + (w.left.isEmpty() ? '\nThe records it had made were deleted again.'
            : '\n' + w.left.size() + ' records it had made could not be deleted. Their Ids are on the job, in Created Ids.');
        job.Created_Ids__c = w.left.isEmpty() ? null : String.join(w.left, ',');
        job.Result__c = null;
        job.Work__c = null;
        update as system job;
        tell(job.Id, 'Deep clone failed', job.Name + ': ' + job.Error__c.abbreviate(500));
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
