/**
 * Agent action: look at a clone job.
 *
 * Reads only. It copies nothing, starts nothing and continues nothing, so a question about a job
 * can never turn into a run. Only the user who made a job can look at it.
 *
 * describe() is the one wording for the state of a job. The run action uses it too, for a job that
 * was already started.
 */
public with sharing class DeepCloneStatus {

    public class Request {
        @InvocableVariable(label='Job Number' description='Number of the clone job to look at, for example CLONE-0007. Empty lists the user\'s latest clone jobs.')
        public String jobNumber;
    }

    public class Response {
        @InvocableVariable(label='Status' description='Draft (previewed, NOT run, nothing copied), Running (being copied in the background, not complete yet), Undoing (it failed and what it made is being deleted again), Stopped (not finished and nothing seems to work on it; it can be continued), Done, Failed (nothing is left behind), CleanupNeeded (it failed and records it made still exist; continuing it tries to delete them again), NotFound, or List.')
        public String status;

        @InvocableVariable(label='New Record Id' description='Id of the new top record of a job that is Done. Empty when children were copied into an existing record.')
        public String newRecordId;

        @InvocableVariable(label='Result Message' description='What the job did, how far it is, what its plan was, or why it failed.')
        public String resultMessage;
    }

    public class State {
        public String status;
        public String newRecordId = '';
        public String message;
    }

    @InvocableMethod(label='Check Deep Clone' description='Reads the state of one clone job, or lists the user\'s latest clone jobs. Changes nothing and starts nothing.')
    public static List<Response> check(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request q : requests) {
            out.add(String.isBlank(q.jobNumber) ? latest() : checkOne(q.jobNumber));
        }
        return out;
    }

    private static Response checkOne(String jobNumber) {
        Response resp = new Response();
        String num = DeepCloneRun.normalise(jobNumber);
        Id me = UserInfo.getUserId();
        List<Clone_Job__c> jobs = [
            SELECT Id, Name, Status__c, Stopped__c, Chain__c, Summary__c, Result__c, Error__c, New_Root_Id__c, CreatedDate
            FROM Clone_Job__c
            WHERE Name = :num AND CreatedById = :me
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (jobs.isEmpty()) {
            resp.status = 'NotFound';
            resp.newRecordId = '';
            resp.resultMessage = 'There is no clone job ' + num + ' that you previewed.';
            return resp;
        }
        State s = describe(jobs[0], jobs[0].Stopped__c);
        resp.status = s.status;
        resp.newRecordId = s.newRecordId;
        resp.resultMessage = s.message;
        return resp;
    }

    /** @param stopped true when the job is unfinished and nothing works on it any more */
    public static State describe(Clone_Job__c job, Boolean stopped) {
        State s = new State();
        s.status = stopped ? 'Stopped' : job.Status__c;
        String name = 'Clone job ' + job.Name;
        if (job.Status__c == 'Done') {
            s.newRecordId = job.New_Root_Id__c == null ? '' : job.New_Root_Id__c;
            s.message = job.Result__c;
        } else if (job.Status__c == 'Draft') {
            Long minutes = (Datetime.now().getTime() - job.CreatedDate.getTime()) / 60000;
            s.message = name + ' is a draft. Its plan was previewed ' + minutes + ' minutes ago and has NOT been run: nothing was copied. ' +
                'It runs only when the user confirms this plan:\n' + job.Summary__c;
        } else if (job.Status__c == 'Running' || job.Status__c == 'Undoing') {
            s.message = job.Result__c;
            if (stopped) {
                // No chain: it was stopped for certain. A chain that is silent for ten minutes can also just be waiting.
                s.message += '\n' + (job.Chain__c == null
                        ? 'It has STOPPED before it was finished, and nothing is working on it now. '
                        : 'Nothing has happened on it for more than ten minutes. It has most likely STOPPED before it was finished; it can also be that Salesforce is slow to start its next part. ') +
                    (job.Status__c == 'Running' ? 'The records made so far exist, but the copy is not complete. ' : 'Some of the records it had made still exist. ') +
                    'It goes on where it left off when the user asks to continue clone job ' + job.Name + '. Continuing is safe either way: no record is copied twice.';
            }
        } else if (job.Status__c == 'CleanupNeeded') {
            s.message = name + ' failed, and records it had made still exist. ' + job.Error__c +
                '\nSomeone has to look at those records: why they could not be deleted, and whether they can go. To try deleting them again, the user can ask to continue clone job ' +
                job.Name + '. Records that were deleted by hand in the meantime count as gone. Until this job is Failed, which means nothing is left, this should not be cloned again.';
        } else {
            s.message = name + ' failed and left nothing behind: ' + job.Error__c +
                '\nA failed job cannot be run again. Change the plan and preview again.';
        }
        return s;
    }

    private static Response latest() {
        Response resp = new Response();
        resp.status = 'List';
        resp.newRecordId = '';
        Id me = UserInfo.getUserId();
        List<String> lines = new List<String>();
        for (Clone_Job__c job : [
                SELECT Name, Status__c, Stopped__c, Record_Count__c, Source_Object__c, Source_Name__c, CreatedDate
                FROM Clone_Job__c WHERE CreatedById = :me WITH SYSTEM_MODE ORDER BY CreatedDate DESC, Name DESC LIMIT 10]) {
            lines.add('- ' + job.Name + ': ' + (job.Stopped__c ? 'Stopped' : job.Status__c) + ', ' + job.Source_Object__c +
                (job.Source_Name__c == null ? '' : ' "' + job.Source_Name__c + '"') +
                (job.Record_Count__c == null ? '' : ', ' + job.Record_Count__c.intValue() + ' records') +
                ', previewed ' + job.CreatedDate.format('yyyy-MM-dd HH:mm'));
        }
        resp.resultMessage = lines.isEmpty() ? 'You have no clone jobs.' :
            'Your latest clone jobs. A Draft was previewed but never run, so it copied nothing.\n' + String.join(lines, '\n');
        return resp;
    }
}