/**
 * Agent action: preview a deep clone. Writes nothing except a draft Clone_Job__c row.
 *
 * The summary it returns is the engine's own reading of the request, so what the user confirms
 * is what will run. The run action takes only the job number. A saved template can supply the
 * selections: the one the request names, or else the default an admin set for the object. The job
 * keeps the result, not the name.
 *
 * maxDepth, maxRecords, maxLists, backgroundAbove and allowedObjects have no defaults here: the
 * agent passes them as literals, so the limits live in one visible place (the agent script).
 */
public with sharing class DeepClonePreview {

    public class Request {
        @InvocableVariable(required=true label='Source Record' description='Id (15 or 18 characters) or Lightning URL of the record to clone.')
        public String sourceRecord;

        @InvocableVariable(label='Include Children' description='Comma-separated child relationship paths to copy in addition to the defaults, exactly as a preview lists them, for example: Contacts, Menus__r.Menu_Items__r. The word all copies every related list of the record that holds records. A star after a name (Cases*) copies that list at all levels: the same list again below each of its records. Empty copies only the defaults.')
        public String includeChildren;

        @InvocableVariable(label='Exclude Children' description='Comma-separated child relationship paths to leave out. The word all leaves out every default, so only the paths in Include Children are copied.')
        public String excludeChildren;

        @InvocableVariable(label='Clear Fields' description='Comma-separated fields not to copy. A field name alone means the record itself; Object.Field means every copied record of that object.')
        public String clearFields;

        @InvocableVariable(label='Set Fields' description='Semicolon-separated name=value pairs. A field name alone changes the record itself, for example Name={value} (Copy). Object.Field changes every copied record of that object. {value} stands for the source value. On date fields +30d or -7d moves the source date, and today is allowed. null empties a field.')
        public String setFields;

        @InvocableVariable(label='Child Filters' description='Semicolon-separated path=condition pairs that limit which child records are copied, for example: Cases=IsClosed = false. The condition is a SOQL WHERE condition on the child object. A list named here is copied, also when Include Children does not name it.')
        public String childFilters;

        @InvocableVariable(label='Target Parent' description='Optional. Id of an existing record of the same object as the source. When given, the source record itself is not copied and its children are copied into this record.')
        public String targetParent;

        @InvocableVariable(label='Copies' description='How many copies to make. 1 when empty.')
        public Decimal copies;

        @InvocableVariable(label='Template' description='Optional. Name of a saved clone template for this object. Its selections are used, and what the other inputs say is added on top and wins. Empty uses the default template an admin set for the object, if there is one. The word none uses no template.')
        public String template;

        @InvocableVariable(label='Accept Automation' description='Optional. Comma-separated child relationship paths that are copied although automation in this org already makes records in them when their parent is saved. Without it, a run stops when it finds such records, because the list would be doubled.')
        public String acceptAutomation;

        @InvocableVariable(required=true label='Max Depth' description='How many levels of children below the source record may be copied.')
        public Decimal maxDepth;

        @InvocableVariable(required=true label='Max Records' description='The most records one clone may create.')
        public Decimal maxRecords;

        @InvocableVariable(required=true label='Allowed Objects' description='Comma-separated API names of the objects whose records may be deep cloned.')
        public String allowedObjects;

        @InvocableVariable(label='Background Above' description='A clone with more records than this runs in the background, in parts. Empty: everything runs in one go.')
        public Decimal backgroundAbove;

        @InvocableVariable(label='Max Lists' description='The most related lists one clone may copy. Every level of a list that is copied at all levels counts as one. Empty: only the Salesforce limits hold.')
        public Decimal maxLists;
    }

    public class Response {
        @InvocableVariable(label='Ok' description='True when the plan is valid and a job was saved.')
        public Boolean ok;

        @InvocableVariable(label='Job Number' description='Number of the saved clone job, for example CLONE-0007. Empty when the plan is not valid.')
        public String jobNumber;

        @InvocableVariable(label='Record Count' description='How many records the clone would create.')
        public Decimal recordCount;

        @InvocableVariable(label='Summary' description='What would be copied, field changes, automation and warnings; or why the plan is not valid.')
        public String summary;
    }

    @InvocableMethod(label='Preview Deep Clone' description='Works out what a deep clone of one record would copy and saves it as a draft clone job. Copies nothing.')
    public static List<Response> preview(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request q : requests) {
            out.add(previewOne(q));
        }
        return out;
    }

    private static Response previewOne(Request q) {
        Response resp = new Response();
        resp.ok = false;
        resp.jobNumber = '';
        resp.recordCount = 0;

        if (q.copies != null && (q.copies < 1 || q.copies > q.maxRecords || q.copies != q.copies.round(System.RoundingMode.DOWN))) {
            resp.summary = 'This plan cannot be used. Nothing was saved.\n- copies must be a whole number from 1 to ' + q.maxRecords + '.';
            return resp;
        }

        DeepClonePlan.Request p = new DeepClonePlan.Request();
        p.sourceRecord = q.sourceRecord;
        p.includeChildren = q.includeChildren;
        p.excludeChildren = q.excludeChildren;
        p.clearFields = q.clearFields;
        p.setFields = q.setFields;
        p.childFilters = q.childFilters;
        p.targetParent = q.targetParent;
        p.copies = q.copies == null ? 1 : q.copies.intValue();
        p.maxDepth = q.maxDepth == null ? 0 : q.maxDepth.intValue();
        p.maxRecords = q.maxRecords == null ? 0 : q.maxRecords.intValue();
        p.maxRecords = Math.min(p.maxRecords, DeepCloneBackground.MAX_RECORDS);
        p.allowedObjects = q.allowedObjects;
        p.backgroundAbove = q.backgroundAbove == null ? null : q.backgroundAbove.intValue();
        p.maxLists = q.maxLists == null ? null : q.maxLists.intValue();
        p.acceptAutomation = q.acceptAutomation;
        // The template the request names, or else the default an admin set for the object. "none": no template.
        String named = q.template == null ? '' : q.template.trim();
        String problem = named == '' ? DeepCloneTemplate.applyDefault(p) : (named.equalsIgnoreCase('none') ? null : DeepCloneTemplate.apply(p, named));
        if (problem != null) {
            resp.summary = 'This plan cannot be used. Nothing was saved.\n- ' + problem + defaultHint(p);
            return resp;
        }
        DeepClonePlan.loadRules(p);

        DeepClonePlan.Resolved r;
        try {
            r = DeepClonePlan.resolve(p, true);
        } catch (Exception e) {
            resp.summary = 'The plan could not be worked out: ' + e.getMessage();
            return resp;
        }
        if (r.errors.isEmpty() && r.background && !DeepCloneBackground.fits(r)) { r.errors.add(DeepCloneBackground.TOO_LARGE); }
        if (!r.errors.isEmpty()) {
            resp.summary = 'This plan cannot be used. Nothing was saved.\n- ' + String.join(r.errors, '\n- ') + defaultHint(p);
            if (r.nodes.size() > 1 || !r.available.isEmpty()) {
                resp.summary += '\n\nWhat was found so far:\n' + DeepClonePlan.summary(r);
            }
            return resp;
        }

        String summary = DeepClonePlan.summary(r);
        p.fingerprint = DeepClonePlan.fingerprint(r);
        Clone_Job__c job = new Clone_Job__c(
            Status__c = 'Draft',
            Source_Id__c = r.sourceId,
            Source_Object__c = r.rootObject,
            Source_Name__c = r.rootName == null ? null : r.rootName.left(255),
            Plan__c = JSON.serialize(p),
            Summary__c = summary.left(32768),
            Record_Count__c = r.total * r.copies
        );
        insert as system job;
        job = [SELECT Name FROM Clone_Job__c WHERE Id = :job.Id WITH SYSTEM_MODE];

        resp.ok = true;
        resp.jobNumber = job.Name;
        resp.recordCount = r.total * r.copies;
        resp.summary = 'Clone job ' + job.Name + ' (draft, nothing copied yet)\n' + summary +
            '\n\nTo copy: the user confirms, then run clone job ' + job.Name + '.' +
            (String.isBlank(p.template) ? DeepCloneTemplate.namesFor(r.rootObject) : '') + stoppedJobs();
        return resp;
    }

    /** A user who named no template must hear that one was used, when the plan it led to is refused. */
    private static String defaultHint(DeepClonePlan.Request p) {
        return p.templateIsDefault != true ? '' : '\n- The default clone template "' + p.template +
            '", set by an admin, is part of this request although the request did not name it. If it is the reason, ask for the clone without a template.';
    }

    /**
     * A background job that has stopped waits for its user. A user who comes back for another clone hears
     * about it here, as a fact and not as a second question: the answer to this plan is about this plan only.
     */
    private static String stoppedJobs() {
        Id me = UserInfo.getUserId();
        List<String> names = new List<String>();
        for (Clone_Job__c job : [SELECT Name FROM Clone_Job__c WHERE CreatedById = :me AND Stopped__c = true WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 5]) {
            names.add(job.Name);
        }
        Boolean one = names.size() == 1;
        return names.isEmpty() ? '' : '\n\nFor the user to know, after the plan and not as a question: ' + String.join(names, ', ') +
            (one ? ' is an earlier clone job that has' : ' are earlier clone jobs that have') + ' stopped before finishing. Confirming this plan does not continue ' +
            (one ? 'it. It goes' : 'them. Each goes') + ' on only when the user asks to continue it by its number.';
    }
}