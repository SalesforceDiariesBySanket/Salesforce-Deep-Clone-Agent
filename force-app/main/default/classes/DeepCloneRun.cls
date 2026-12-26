/**
 * Agent action: run a clone job that a preview saved.
 *
 * Takes only the job number, so the plan cannot change between the user's confirmation and
 * the run. The job row is locked while it runs and leaves Draft exactly once:
 *   - a second call for the same job copies nothing and returns the state of the job;
 *   - a failed run saves nothing (savepoint) and the job becomes Failed;
 *   - a run that breaks a Salesforce limit saves nothing and the job stays Draft, so that it can
 *     still run in the background;
 *   - a large plan starts in the background (DeepCloneBackground).
 *
 * Starting a plan and going on with an old job are two different things to agree to, so they are two
 * operations. "start" runs a draft and never touches a job that was started before. "continue" goes on
 * with a background job that has stopped, or tries the cleanup of a failed job again, and never starts
 * a draft. A "yes" to a new plan can therefore not set an old job in motion, or the other way round.
 * Any other operation is refused before anything is read.
 *
 * Only the user who made the preview can run it. To look at a job without running it, there is
 * DeepCloneStatus.
 */
public with sharing class DeepCloneRun {

    public class Request {
        @InvocableVariable(required=true label='Job Number' description='Number of the clone job a preview returned, for example CLONE-0007.')
        public String jobNumber;

        @InvocableVariable(required=true label='Draft Valid Minutes' description='How many minutes after its preview a draft job may still be run.')
        public Decimal draftValidMinutes;

        @InvocableVariable(required=true label='Min Read Seconds' description='How many seconds after its preview a job may be run at the earliest, so that a person has seen the plan.')
        public Decimal minReadSeconds;

        @InvocableVariable(label='In Background' description='True to copy in the background, in parts, a plan that would normally run in one go. Large plans always do.')
        public Boolean inBackground;

        @InvocableVariable(label='Operation' description='start (also when empty): run a draft job whose plan the user has just confirmed. continue: go on with a job that was started earlier and has stopped, or try again to delete what a failed job left behind. start never continues a job, and continue never starts a draft.')
        public String operation;
    }

    public class Response {
        @InvocableVariable(label='Ok' description='True when the records exist: this run created them, or an earlier run of the same job did.')
        public Boolean ok;

        @InvocableVariable(label='Status' description='Done, Running (being copied in the background, not complete yet), Undoing (it failed in the background and what it made is being deleted again), Stopped (not finished and nothing seems to work on it; it goes on only when the user asks to continue it), Failed (nothing is left behind), CleanupNeeded (it failed and records it made still exist), Draft (a plan that was never started: continue does not start it), TooHeavy (broke a Salesforce limit, nothing copied, can still run in the background), TooSoon (the user has not seen the plan yet), Expired (too old, or the records changed since the preview), Busy, NotFound, or Refused (the operation is neither start nor continue; nothing was done).')
        public String status;

        @InvocableVariable(label='New Record Id' description='Id of the new top record. Empty when children were copied into an existing record: that record is not new.')
        public String newRecordId;

        @InvocableVariable(label='Result Message' description='What was created, with a link, or why the run failed.')
        public String resultMessage;
    }

    @InvocableMethod(label='Run Deep Clone' description='With operation start: runs a draft clone job once, all or nothing; a large job runs in the background. Running the same job again copies nothing. With operation continue: a background job that had stopped goes on where it left off, and a failed job that left records behind tries to delete them again.')
    public static List<Response> run(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request q : requests) {
            out.add(runOne(q));
        }
        return out;
    }

    private static Response runOne(Request q) {
        Response resp = new Response();
        resp.ok = false;
        resp.newRecordId = '';

        String operation = q.operation == null ? '' : q.operation.trim().toLowerCase();
        if (operation != '' && operation != 'start' && operation != 'continue') {
            resp.status = 'Refused';
            resp.resultMessage = 'Nothing was done. The operation "' + q.operation.trim().abbreviate(40) + '" is not known: it is start or continue.';
            return resp;
        }
        String num = normalise(q.jobNumber);
        Id me = UserInfo.getUserId();
        List<Clone_Job__c> jobs;
        try {
            jobs = [
            SELECT Id, Name, Status__c, Stopped__c, Chain__c, Plan__c, Summary__c, Result__c, Error__c, New_Root_Id__c, Record_Count__c, CreatedDate
            FROM Clone_Job__c
            WHERE Name = :num AND CreatedById = :me
            WITH SYSTEM_MODE
            LIMIT 1
            FOR UPDATE
            ];
        } catch (QueryException e) {
            resp.status = 'Busy';
            resp.resultMessage = 'Clone job ' + num + ' is being run right now. Nothing was started a second time. Ask for this job again in a minute to see its result.';
            return resp;
        }
        if (jobs.isEmpty()) {
            resp.status = 'NotFound';
            resp.resultMessage = 'There is no clone job ' + num + ' that you previewed. Preview the clone first.';
            return resp;
        }
        Clone_Job__c job = jobs[0];

        Boolean toContinue = operation == 'continue';
        if (job.Status__c != 'Draft') {
            // Already started: nothing is copied a second time. It goes on only when that is what was asked.
            Boolean waits = job.Stopped__c || job.Status__c == 'CleanupNeeded';
            Boolean resumed = toContinue && DeepCloneBackground.resume(job);
            DeepCloneStatus.State s = DeepCloneStatus.describe(job, job.Stopped__c && !resumed);
            resp.ok = job.Status__c == 'Done';
            resp.status = resumed && job.Status__c == 'CleanupNeeded' ? 'Undoing' : s.status;
            resp.newRecordId = s.newRecordId;
            if (resumed && job.Status__c == 'CleanupNeeded') {
                resp.resultMessage = 'Clone job ' + job.Name + ': the cleanup has been started again. The records this failed job left behind are being deleted. ' +
                    'It is NOT done yet. The user gets a notification, and can ask for this job number: Failed then means nothing is left, CleanupNeeded that some still could not be deleted.';
            } else if (resumed) {
                resp.resultMessage = s.message + '\nIt had stopped. It has been started again and goes on where it left off.';
            } else if (toContinue) {
                resp.resultMessage = 'Nothing was continued: clone job ' + job.Name + ' is not waiting to be continued.\n' + s.message;
            } else {
                resp.resultMessage = (resp.ok ? 'Clone job ' + job.Name + ' already ran earlier. Nothing was copied again.\n' : '') + s.message +
                    (waits ? '\nThis call starts new plans only, so it changed nothing on this job.' : '');
            }
            return resp;
        }
        if (toContinue) {
            DeepCloneStatus.State s = DeepCloneStatus.describe(job, false);
            resp.status = s.status;
            resp.resultMessage = 'Nothing was continued and nothing was copied: clone job ' + job.Name + ' was never started, so there is nothing to go on with.\n' + s.message;
            return resp;
        }
        Integer validMinutes = q.draftValidMinutes == null ? 0 : q.draftValidMinutes.intValue();
        if (job.CreatedDate.addMinutes(validMinutes) < Datetime.now()) {
            resp.status = 'Expired';
            resp.resultMessage = 'Clone job ' + job.Name + ' was previewed more than ' + validMinutes +
                ' minutes ago, so the data may have changed. Preview again and confirm the new plan.';
            return resp;
        }
        // An agent that previews and runs in one go has shown the plan to nobody.
        if (q.minReadSeconds != null && job.CreatedDate.addSeconds(q.minReadSeconds.intValue()) > Datetime.now()) {
            resp.status = 'TooSoon';
            resp.resultMessage = 'Nothing was copied. Clone job ' + job.Name + ' was previewed only seconds ago, so the user has not seen this plan yet. ' +
                'Show the user the plan of ' + job.Name + ' and wait for their answer. Do not run it again before that.';
            return resp;
        }

        Savepoint sp = Database.setSavepoint();
        try {
            DeepClonePlan.Request p = (DeepClonePlan.Request) JSON.deserialize(job.Plan__c, DeepClonePlan.Request.class);
            String oldRules = p.neverCopyObjects + '|' + p.neverCopyFields;
            DeepClonePlan.loadRules(p);
            if (oldRules != p.neverCopyObjects + '|' + p.neverCopyFields) {
                resp.status = 'Expired';
                resp.resultMessage = 'An admin changed the rules for what may be copied since clone job ' + job.Name +
                    ' was previewed. Nothing was copied. Preview again and confirm the new plan.';
                return resp;
            }
            // The same goes for the settings: a plan made under other settings is not the one an admin allows now.
            String oldSettings = DeepClonePlan.settingsKey(p);
            DeepClonePlan.loadSettings(p);
            if (oldSettings != DeepClonePlan.settingsKey(p)) {
                resp.status = 'Expired';
                resp.resultMessage = 'An admin changed the Deep Clone settings (one of the limits of a clone) since clone job ' + job.Name +
                    ' was previewed. Nothing was copied. Preview again and confirm the new plan.';
                return resp;
            }
            DeepClonePlan.Resolved r = DeepClonePlan.resolve(p, false);
            if (!r.errors.isEmpty()) {
                throw new DeepClonePlan.PlanException('The plan is no longer valid: ' + String.join(r.errors, ' | '));
            }
            if (p.fingerprint != DeepClonePlan.fingerprint(r)) {
                resp.status = 'Expired';
                resp.resultMessage = 'The records to copy have changed since clone job ' + job.Name + ' was previewed: records were added, removed or edited. Nothing was copied. Preview again and confirm the new plan.';
                return resp;
            }
            if (r.background || q.inBackground == true) {
                DeepCloneBackground.start(job, p, r);
                resp.status = 'Running';
                resp.resultMessage = 'Clone job ' + job.Name + ' has started in the background. It is NOT done yet. ' + r.total * r.copies +
                    ' records will be created. The user gets a notification when it is done, and can ask how far this job number is at any time.';
                return resp;
            }
            DeepCloneEngine.Result res = DeepCloneEngine.run(r);

            job.Status__c = 'Done';
            job.New_Root_Id__c = res.rootIds.isEmpty() ? null : res.rootIds[0];
            job.Record_Count__c = res.createdIds.size();
            job.Created_Ids__c = String.join(res.createdIds, ',').left(131072);
            job.Result__c = resultText(job.Name, r, res).left(32768);
            job.Error__c = null;
            update as system job;

            resp.ok = true;
            resp.status = 'Done';
            resp.newRecordId = job.New_Root_Id__c == null ? '' : job.New_Root_Id__c;
            resp.resultMessage = job.Result__c;
        } catch (Exception e) {
            Database.rollback(sp);
            if (DeepCloneBackground.isLimit(e.getMessage())) {
                resp.status = 'TooHeavy';
                resp.resultMessage = 'Nothing was copied. The automation in this org does too much work to copy these records in one go: ' + e.getMessage() +
                    '\nClone job ' + job.Name + ' is still a draft. If the user agrees, run it again with inBackground true.';
                return resp;
            }
            job.Status__c = 'Failed';
            job.Error__c = e.getMessage().left(32768);
            update as system job;

            resp.status = 'Failed';
            resp.resultMessage = 'Clone job ' + job.Name + ' failed. Nothing was saved. ' + e.getMessage() +
                '\nTo try again, change the plan (for example set or clear the field the error names) and preview again.';
        }
        return resp;
    }

    /** A job number and nothing else: the digits, with or without CLONE- or the words clone, job, number, no. */
    private static final Pattern JOB_NUMBER = Pattern.compile('(?i)[\\W_]*(?:(?:clone|job|number|no)[\\W_]*)*0*(\\d+)[\\W_]*');

    /**
     * "clone-7", "7", "CLONE-0007", "job CLONE-0007." -> "CLONE-0007". Any other text comes back as it is
     * and names no job: a number that stands for something else ("3 copies"), or one of several
     * ("CLONE-0012 (3 copies)"), is never read as the number of a job.
     */
    public static String normalise(String jobNumber) {
        String text = jobNumber == null ? '' : jobNumber.trim();
        Matcher m = JOB_NUMBER.matcher(text);
        return m.matches() ? 'CLONE-' + m.group(1).leftPad(4, '0') : text;
    }

    private static final Integer MAX_ROOT_LINES = 20;
    /** Room for the warnings of a result, so that the lines after them are never cut off. */
    private static final Integer MAX_WARNING_TEXT = 30000;

    /**
     * No full URLs here: the agent platform masks them in replies. The Id and the path are
     * enough for a person or another agent to open the record.
     */
    public static String resultText(String jobName, DeepClonePlan.Resolved r, DeepCloneEngine.Result res) {
        List<String> out = new List<String>();
        out.add('Clone job ' + jobName + ' is done. ' + res.createdIds.size() + ' records were created.');
        // A plan of everything that stopped early: the copy is a part, and its result says so as its plan did.
        if (r.request != null && r.request.stopped != null) {
            out.add('This is NOT everything below the record: ' + r.request.stopped + '. The plan of this job names them.');
        }
        if (r.targetParentId != null) {
            out.add('The children were copied into the existing ' + r.rootObject + ' record with Id ' + r.targetParentId +
                '. That record is NOT new: it was there before, and it must not be deleted to undo this clone.');
        } else {
            // Many copies must not push the warnings out of the text: the first ones are named, the job lists them all.
            List<Id> shown = new List<Id>();
            for (Id rootId : res.rootIds) { if (shown.size() < MAX_ROOT_LINES) { shown.add(rootId); } }
            DeepClonePlan.ObjInfo info = DeepClonePlan.info(r.rootObject);
            Map<Id, String> names = new Map<Id, String>();
            if (info.nameField != null) {
                for (SObject row : Database.queryWithBinds(
                        'SELECT Id, ' + info.nameField + ' FROM ' + r.rootObject + ' WHERE Id IN :ids',
                        new Map<String, Object>{ 'ids' => shown }, AccessLevel.USER_MODE)) {
                    names.put(row.Id, String.valueOf(row.get(info.nameField)));
                }
            }
            for (Id rootId : shown) {
                out.add('New ' + r.rootObject + ' record: ' + (names.containsKey(rootId) ? '"' + names.get(rootId) + '", ' : '') +
                    'Id ' + rootId + ', open it at /lightning/r/' + r.rootObject + '/' + rootId + '/view');
            }
            if (res.rootIds.size() > shown.size()) {
                out.add('And ' + (res.rootIds.size() - shown.size()) + ' more new ' + r.rootObject + ' records.');
            }
        }
        for (String o : res.objectOrder) {
            out.add('- ' + o + ': ' + res.counts.get(o));
        }
        if (!res.warnings.isEmpty()) {
            out.add('Warnings:');
            // The field holds 32,768 characters. A warning is not cut in the middle, and none is left out without a word.
            Integer used = String.join(out, '\n').length();
            Integer fitted = 0;
            for (String w : res.warnings) {
                if (used + w.length() + 3 > MAX_WARNING_TEXT) { break; }
                out.add('- ' + w);
                used += w.length() + 3;
                fitted++;
            }
            if (fitted < res.warnings.size()) {
                out.add('- There were ' + (res.warnings.size() - fitted) + ' more warnings than fit in this text. Check the copies before using them.');
            }
        }
        out.add('Lookups to records outside the copied tree point at the same records as the source. The copies were saved as new records, so save-time automation ran on them.');
        out.add('The Id of every record this job made is on the clone job, in Created Ids.');
        return String.join(out, '\n');
    }
}