/**
 * Agent action: run a clone job that a preview saved.
 *
 * Takes only the job number, so the plan cannot change between the user's confirmation and
 * the run. The job row is locked while it runs and leaves Draft exactly once:
 *   - a second call for the same job copies nothing and returns the first result;
 *   - a failed run saves nothing (savepoint) and the job becomes Failed;
 *   - a run that breaks a Salesforce limit saves nothing and the job stays Draft, so that it can
 *     still run in the background;
 *   - a large plan starts in the background (DeepCloneBackground). Calling again shows its progress.
 * Only the user who made the preview can run it.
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
    }

    public class Response {
        @InvocableVariable(label='Ok' description='True when the records exist: this run created them, or an earlier run of the same job did.')
        public Boolean ok;

        @InvocableVariable(label='Status' description='Done, Running (being copied in the background, not complete yet), Failed, TooHeavy (broke a Salesforce limit, nothing copied, can still run in the background), TooSoon (the user has not seen the plan yet), Expired (too old, or the records changed since the preview), Busy or NotFound.')
        public String status;

        @InvocableVariable(label='New Record Id' description='Id of the new top record.')
        public String newRecordId;

        @InvocableVariable(label='Result Message' description='What was created, with a link, or why the run failed.')
        public String resultMessage;
    }

    @InvocableMethod(label='Run Deep Clone' description='Runs a draft clone job once, all or nothing; a large job runs in the background. Running the same job again copies nothing and returns its result or its progress.')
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

        String num = normalise(q.jobNumber);
        Id me = UserInfo.getUserId();
        List<Clone_Job__c> jobs;
        try {
            jobs = [
            SELECT Id, Name, Status__c, Plan__c, Result__c, Error__c, New_Root_Id__c, Record_Count__c, Created_Ids__c, CreatedDate, LastModifiedDate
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

        if (job.Status__c == 'Done') {
            resp.ok = true;
            resp.status = 'Done';
            resp.newRecordId = job.New_Root_Id__c;
            resp.resultMessage = 'Clone job ' + job.Name + ' already ran earlier. Nothing was copied again.\n' + job.Result__c;
            return resp;
        }
        if (job.Status__c == 'Running' || job.Status__c == 'Undoing') {
            Boolean resumed = DeepCloneBackground.resumeIfStuck(job);
            resp.status = 'Running';
            resp.resultMessage = job.Result__c + (resumed ? ' It had stopped, so it was started again where it left off.' : '');
            return resp;
        }
        if (job.Status__c == 'Failed') {
            resp.status = 'Failed';
            resp.resultMessage = 'Clone job ' + job.Name + ' failed earlier' + (String.isBlank(job.Created_Ids__c) ? ' and left nothing behind: ' : ': ') + job.Error__c +
                '\nA failed job cannot be run again. Change the plan and preview again.';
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
                    ' records will be created. The user gets a notification when it is done, and can ask for this job number to see how far it is.';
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
            resp.newRecordId = job.New_Root_Id__c;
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

    /** "clone-7", "7", "CLONE-0007" -> "CLONE-0007" */
    private static String normalise(String jobNumber) {
        String digits = jobNumber == null ? '' : jobNumber.replaceAll('[^0-9]', '');
        if (digits == '') { return jobNumber == null ? '' : jobNumber.trim(); }
        return 'CLONE-' + digits.replaceFirst('^0+(?=.)', '').leftPad(4, '0');
    }

    /**
     * No full URLs here: the agent platform masks them in replies. The Id and the path are
     * enough for a person or another agent to open the record.
     */
    public static String resultText(String jobName, DeepClonePlan.Resolved r, DeepCloneEngine.Result res) {
        List<String> out = new List<String>();
        out.add('Clone job ' + jobName + ' is done. ' + res.createdIds.size() + ' records were created.');
        if (r.targetParentId != null) {
            out.add('The children were copied into the existing ' + r.rootObject + ' record with Id ' + r.targetParentId + '.');
        } else {
            DeepClonePlan.ObjInfo info = DeepClonePlan.info(r.rootObject);
            Map<Id, String> names = new Map<Id, String>();
            if (info.nameField != null) {
                for (SObject row : Database.queryWithBinds(
                        'SELECT Id, ' + info.nameField + ' FROM ' + r.rootObject + ' WHERE Id IN :ids',
                        new Map<String, Object>{ 'ids' => res.rootIds }, AccessLevel.USER_MODE)) {
                    names.put(row.Id, String.valueOf(row.get(info.nameField)));
                }
            }
            for (Id rootId : res.rootIds) {
                out.add('New ' + r.rootObject + ' record: ' + (names.containsKey(rootId) ? '"' + names.get(rootId) + '", ' : '') +
                    'Id ' + rootId + ', open it at /lightning/r/' + r.rootObject + '/' + rootId + '/view');
            }
        }
        for (String o : res.objectOrder) {
            out.add('- ' + o + ': ' + res.counts.get(o));
        }
        if (!res.warnings.isEmpty()) {
            out.add('Warnings:');
            for (String w : res.warnings) { out.add('- ' + w); }
        }
        out.add('Lookups to records outside the copied tree point at the same records as the source. The copies were saved as new records, so save-time automation ran on them.');
        return String.join(out, '\n');
    }
}