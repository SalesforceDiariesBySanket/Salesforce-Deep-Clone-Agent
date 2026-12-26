/**
 * Agent action: clone templates.
 *
 * A template is a saved selection for one object: which related lists to copy or leave out, which
 * fields to change, which rows to keep. It holds no record, no limits and no admin rules, so using
 * one can never copy more than the same request typed by hand.
 *
 *   save: stores the selections of a plan the user previewed, under a name.
 *   list: the templates the user can see, with what each one holds.
 * A preview that names a template calls apply(): the template's selections, with the request on top.
 * A preview that names none calls applyDefault(): the same, with the template an admin marked as the
 * default for the object (Default__c). Only a user who may edit that field can tick it, or replace what
 * a default template holds. The agent itself cannot make a template the default.
 *
 * Templates are read and written here in system mode: access to this class, which comes with the Deep
 * Clone User permission set, is the gate. Their content only ever comes from a plan the engine has
 * checked. Renaming and deleting happens on the Clone Templates tab, by the owner.
 *
 * A template is shared: everyone who may use the agent sees its field values and filters. Whether a value
 * belongs to one record or one person is for the agent to notice and ask about before it saves.
 */
public with sharing class DeepCloneTemplate {

    public class Request {
        @InvocableVariable(required=true label='Operation' description='save or list.')
        public String operation;

        @InvocableVariable(label='Job Number' description='For save: number of the previewed clone job whose plan becomes the template, for example CLONE-0007.')
        public String jobNumber;

        @InvocableVariable(label='Template Name' description='For save: the name the user gave the template.')
        public String templateName;

        @InvocableVariable(label='Note' description='For save, optional: one sentence on what the template is for.')
        public String note;

        @InvocableVariable(label='Replace Existing' description='For save: true only after the user agreed to replace their own template of the same name.')
        public Boolean replaceExisting;

        @InvocableVariable(label='For Object' description='For list, optional: the API name of an object, or the Id of a record, to list only the templates for that object. Empty lists all.')
        public String forObject;
    }

    public class Response {
        @InvocableVariable(label='Ok' description='True when the template was saved, or the list was read.')
        public Boolean ok;

        @InvocableVariable(label='Message' description='What was saved, the templates found, or why nothing was saved.')
        public String message;
    }

    @InvocableMethod(label='Clone Templates' description='Saves the selections of a previewed clone job as a named template, or lists the saved templates. Copies nothing.')
    public static List<Response> handle(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request q : requests) {
            Response resp = new Response();
            resp.ok = false;
            String operation = q.operation == null ? '' : q.operation.trim().toLowerCase();
            if (operation == 'save') {
                save(q, resp);
            } else if (operation == 'list') {
                listThem(q, resp);
            } else {
                resp.message = 'operation must be save or list.';
            }
            out.add(resp);
        }
        return out;
    }

    private static void save(Request q, Response resp) {
        String name = q.templateName == null ? '' : q.templateName.trim();
        if (name == '' || name.length() > 80) {
            resp.message = 'Nothing was saved. Give the template a name of up to 80 characters.';
            return;
        }
        // In a clone request the word none asks for no template, so a template of that name could never be asked for.
        if (name.equalsIgnoreCase('none')) {
            resp.message = 'Nothing was saved. A template cannot be called "' + name + '": in a clone request that word asks for no template. Ask the user for another name.';
            return;
        }
        String num = DeepCloneRun.normalise(q.jobNumber);
        Id me = UserInfo.getUserId();
        List<Clone_Job__c> jobs = [SELECT Name, Plan__c, Source_Object__c FROM Clone_Job__c WHERE Name = :num AND CreatedById = :me WITH SYSTEM_MODE LIMIT 1];
        if (jobs.isEmpty()) {
            resp.message = 'Nothing was saved. There is no clone job ' + num + ' that you previewed. Preview the clone first, then save its plan as a template.';
            return;
        }
        DeepClonePlan.Request p = (DeepClonePlan.Request) JSON.deserialize(jobs[0].Plan__c, DeepClonePlan.Request.class);
        DeepClonePlan.Request tpl = new DeepClonePlan.Request();
        // "Everything" stays "everything": the lists of this one record are not the selection.
        tpl.includeChildren = p.includeAsked != null ? p.includeAsked : p.includeChildren;
        tpl.excludeChildren = p.excludeChildren;
        tpl.clearFields = p.clearFields;
        tpl.setFields = p.setFields;
        tpl.childFilters = p.childFilters;
        tpl.acceptAutomation = String.isBlank(p.acceptAutomation) ? null : p.acceptAutomation;
        String holds = DeepClonePlan.selections(tpl);
        if (holds == null) {
            resp.message = 'Nothing was saved. The plan of ' + jobs[0].Name + ' copies only what is copied by default, so there is nothing to keep in a template.';
            return;
        }

        String objectName = jobs[0].Source_Object__c;
        Clone_Template__c mine;
        Clone_Template__c other;
        Integer owned = 0;
        for (Clone_Template__c t : [SELECT Id, OwnerId, Owner.Name, Default__c FROM Clone_Template__c WHERE Name = :name AND Object__c = :objectName
                                    WITH SYSTEM_MODE ORDER BY LastModifiedDate DESC]) {
            if (t.OwnerId == me) { owned++; }
            if (t.OwnerId == me && mine == null) { mine = t; }
            if (t.OwnerId != me && other == null) { other = t; }
        }
        // A rename on the Clone Templates tab can give two templates one name. Which one to replace is then anybody's guess.
        if (owned > 1) {
            resp.message = 'Nothing was saved. The user has ' + owned + ' templates "' + name + '" for ' + objectName +
                ', so it is not clear which one would be replaced. One of them has to be renamed or deleted on the Clone Templates tab first, or the user picks another name.';
            return;
        }
        if (mine == null && other != null) {
            resp.message = 'Nothing was saved. A template "' + name + '" for ' + objectName + ' already exists and belongs to ' + other.Owner.Name + '. Ask the user for another name.';
            return;
        }
        // Every clone of the object that names no template starts from the default one. What it holds is the admin's to decide.
        if (mine != null && mine.Default__c && !mayChangeDefaults()) {
            resp.message = 'Nothing was saved. "' + name + '" is the default clone template for ' + objectName +
                ', set by an admin, and only an admin can change what it holds. Ask the user for another name.';
            return;
        }
        if (mine != null && q.replaceExisting != true) {
            resp.message = 'Nothing was saved. The user already has a template "' + name + '" for ' + objectName +
                (mine.Default__c ? ', and it is the default for ' + objectName + ' records: every clone that names no template starts from it. Say that when you ask' : '') +
                '. Ask whether to replace it. Only if they agree, save again with replaceExisting true.';
            return;
        }

        String note = String.isBlank(q.note) ? null : q.note.trim().left(255);
        String plan = JSON.serialize(tpl, true);
        if (mine == null) {
            insert as system new Clone_Template__c(Name = name, Object__c = objectName, Plan__c = plan, Description__c = note);
        } else {
            mine.Plan__c = plan;
            if (note != null) { mine.Description__c = note; }
            update as system mine;
        }
        resp.ok = true;
        resp.message = 'Template "' + name + '" for ' + objectName + ' was ' + (mine == null ? 'saved' : 'replaced') + '. It ' + holds + '.' +
            (mine != null && mine.Default__c ? ' It is the default for ' + objectName + ' records: every clone that names no template now starts from it.' : '') +
            (String.isBlank(p.targetParent) ? '' : ' The record the children were copied into is not part of a template.') +
            '\nEveryone who can use the Deep Clone Agent can see and use this template, with the field values and filters in it.' +
            '\nTo use it, name it when cloning a ' + objectName + ' record. Its owner can rename or delete it on the Clone Templates tab.';
    }

    private static void listThem(Request q, Response resp) {
        String objectName = String.isBlank(q.forObject) ? null : q.forObject.trim();
        Id recordId = DeepClonePlan.findId(objectName);
        if (recordId != null) { objectName = recordId.getSObjectType().getDescribe().getName(); }
        List<String> lines = new List<String>();
        List<Clone_Template__c> found = Database.queryWithBinds(
            'SELECT Name, Object__c, Description__c, Plan__c, Default__c, Owner.Name FROM Clone_Template__c' +
            (objectName == null ? '' : ' WHERE Object__c = :objectName') + ' ORDER BY Object__c, Name LIMIT 50',
            new Map<String, Object>{ 'objectName' => objectName }, AccessLevel.SYSTEM_MODE);
        for (Clone_Template__c t : found) {
            DeepClonePlan.Request tpl = read(t);
            String holds = tpl == null ? null : DeepClonePlan.selections(tpl);
            lines.add('- "' + t.Name + '" for ' + t.Object__c + (t.Default__c ? ' (the default: used when a clone names no template)' : '') +
                ', by ' + t.Owner.Name + (String.isBlank(t.Description__c) ? '' : ' (' + t.Description__c + ')') +
                ': ' + (holds == null ? 'cannot be read; save it again from a previewed plan' : holds));
        }
        resp.ok = true;
        resp.message = lines.isEmpty()
            ? 'There are no clone templates' + (objectName == null ? '' : ' for ' + objectName) + ' yet. To make one, preview a clone and ask to save its plan as a template.'
            : 'Clone templates' + (objectName == null ? '' : ' for ' + objectName) + ':\n' + String.join(lines, '\n');
    }

    /**
     * For a preview that names a template: puts its selections into the request. Returns what is wrong,
     * or null. The job keeps the result, so a template that changes later does not change a plan the
     * user has already seen.
     */
    public static String apply(DeepClonePlan.Request p, String templateName) {
        Id sourceId = DeepClonePlan.findId(p.sourceRecord);
        // Without a record the plan itself says what is wrong.
        if (sourceId == null) { return null; }
        String objectName = sourceId.getSObjectType().getDescribe().getName();
        String name = templateName.trim();
        Id me = UserInfo.getUserId();
        // Saving refuses a name that is taken, but a template can be renamed on its tab. Two with one name:
        // the user's own is meant, when there is exactly one. Otherwise nobody can tell, and nothing is guessed.
        List<Clone_Template__c> mine = new List<Clone_Template__c>();
        List<Clone_Template__c> others = new List<Clone_Template__c>();
        Set<String> owners = new Set<String>();
        for (Clone_Template__c t : [SELECT Name, Plan__c, OwnerId, Owner.Name FROM Clone_Template__c WHERE Name = :name AND Object__c = :objectName
                                    WITH SYSTEM_MODE ORDER BY LastModifiedDate DESC]) {
            if (t.OwnerId == me) { mine.add(t); } else { others.add(t); }
            owners.add(t.Owner.Name);
        }
        Clone_Template__c pick = mine.size() == 1 ? mine[0] : (mine.isEmpty() && others.size() == 1 ? others[0] : null);
        if (pick == null && mine.size() + others.size() > 1) {
            return 'There is more than one clone template "' + name + '" for ' + objectName + ' (owned by ' + String.join(new List<String>(owners), ', ') +
                '), so it is not clear which one is meant. One of them has to be renamed or deleted on the Clone Templates tab first.';
        }
        if (pick == null) {
            List<String> names = new List<String>();
            for (Clone_Template__c t : [SELECT Name FROM Clone_Template__c WHERE Object__c = :objectName WITH SYSTEM_MODE ORDER BY Name LIMIT 30]) { names.add('"' + t.Name + '"'); }
            return 'There is no clone template "' + name + '" for ' + objectName + '. ' +
                (names.isEmpty() ? 'No template has been saved for ' + objectName + ' yet.' : 'Templates for ' + objectName + ': ' + String.join(names, ', ') + '.');
        }
        DeepClonePlan.Request tpl = read(pick);
        if (tpl == null) { return 'The clone template "' + pick.Name + '" cannot be read. Save it again from a previewed plan.'; }
        List<String> errors = DeepClonePlan.applyTemplate(p, tpl);
        p.template = pick.Name;
        return errors.isEmpty() ? null : String.join(errors, '\n- ');
    }

    /**
     * For a preview that names no template: the default an admin set for the object. Returns what is wrong
     * with its text or with the request's, or null. Two defaults for one object, or one that cannot be
     * read, are not used: nobody asked for them, so they do not stop the clone, and the plan says so.
     */
    public static String applyDefault(DeepClonePlan.Request p) {
        Id sourceId = DeepClonePlan.findId(p.sourceRecord);
        if (sourceId == null) { return null; }
        String objectName = sourceId.getSObjectType().getDescribe().getName();
        List<Clone_Template__c> defaults = [SELECT Name, Plan__c FROM Clone_Template__c WHERE Object__c = :objectName AND Default__c = true
                                            WITH SYSTEM_MODE ORDER BY Name LIMIT 5];
        if (defaults.isEmpty()) { return null; }
        if (defaults.size() > 1) {
            List<String> names = new List<String>();
            for (Clone_Template__c t : defaults) { names.add('"' + t.Name + '"'); }
            p.templateNote = 'More than one clone template is marked as the default for ' + objectName + ' (' + String.join(names, ', ') +
                '), so none was used. An admin has to untick Default on all but one, on the Clone Templates tab.';
            return null;
        }
        DeepClonePlan.Request tpl = read(defaults[0]);
        if (tpl == null) {
            p.templateNote = 'The default clone template "' + defaults[0].Name + '" for ' + objectName +
                ' cannot be read, so it was not used. An admin has to save it again from a previewed plan.';
            return null;
        }
        List<String> errors = DeepClonePlan.applyTemplate(p, tpl);
        p.template = defaults[0].Name;
        p.templateIsDefault = true;
        return errors.isEmpty() ? null : String.join(errors, '\n- ');
    }

    /** Whether this user may decide what a clone starts from when it names no template: the field permission says so. */
    @TestVisible
    private static Boolean mayChangeDefaults() {
        return Schema.sObjectType.Clone_Template__c.fields.Default__c.isUpdateable();
    }

    /** For a preview that used no template: the templates there are for this object, so the user learns of them. */
    public static String namesFor(String objectName) {
        List<String> names = new List<String>();
        for (Clone_Template__c t : [SELECT Name, Default__c FROM Clone_Template__c WHERE Object__c = :objectName WITH SYSTEM_MODE ORDER BY Name LIMIT 20]) {
            String name = '"' + t.Name + '"' + (t.Default__c ? ' (the default)' : '');
            if (!names.contains(name) && names.size() < 10) { names.add(name); }
        }
        return names.isEmpty() ? '' : '\n\nSaved templates for ' + objectName + ': ' + String.join(names, ', ') +
            '. None was used. To use one, preview again and name it.';
    }

    private static DeepClonePlan.Request read(Clone_Template__c t) {
        try {
            return (DeepClonePlan.Request) JSON.deserialize(t.Plan__c, DeepClonePlan.Request.class);
        } catch (Exception e) {
            return null;
        }
    }
}