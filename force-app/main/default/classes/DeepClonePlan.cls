/**
 * Deep clone, part 1: turns a clone request into a resolved plan (which records, which fields)
 * and a summary the user can confirm.
 *
 * Data access only. Every judgement call (what to include, which fields to change) arrives as
 * an input from the agent. The only defaults here are schema facts:
 *   - a child is copied by default only when it cannot exist without its parent
 *     (required parent field + cascade delete);
 *   - unique and external ID fields are not copied;
 *   - system objects (feeds, history, shares) are never copied.
 *
 * "all" in includeChildren asks for everything below the record: every related list that holds
 * records, at every level, as far as the admin's limits and one request reach. Where the plan stops
 * short of that, its first line says so.
 *
 * The tree is read level by level, 20 lists in one query (readLists), so a plan costs about one
 * query for every 20 lists a level's object has, whether the lists are copied or only looked at.
 *
 * Reads run in user mode, so a user can only clone what they can see.
 */
public with sharing class DeepClonePlan {

    public class PlanException extends Exception {}

    /** The request as the agent sends it. Stored as JSON on Clone_Job__c.Plan__c. */
    public class Request {
        public String sourceRecord;
        public String targetParent;
        public String includeChildren;
        public String excludeChildren;
        public String clearFields;
        public String setFields;
        /** A saved job pins the eligible fields. Templates retain only the relative instruction. */
        public String dateFieldSignature;
        public String childFilters;
        public Integer copies;
        /** Admin settings, filled by loadSettings. The request cannot change them. */
        public Integer maxDepth;
        public Integer maxRecords;
        /** A plan with more records than this is copied in the background, in parts. */
        public Integer backgroundAbove;
        /** The most related lists one clone may copy. */
        public Integer maxLists;
        /** Admin rules, filled by loadRules. The request cannot lift them. */
        public String neverCopyObjects;
        public String neverCopyFields;
        /** Set by the preview: which records it found. The run refuses when they differ. */
        public String fingerprint;
        /** Name of the saved template this plan was built on, if any. */
        public String template;
        /** Field rules (lower case) that came from the template and not from the request itself. */
        public Set<String> templateRules;
        /** includeChildren as it was asked, before "all" became the lists this one record has. */
        public String includeAsked;
        /**
         * Set by the preview of a plan that asked for everything: includeChildren then names every list
         * the user saw in the plan, and the run copies those and no other.
         */
        public Boolean exactLists;
        /** Set by the preview of a plan that asked for everything and stopped early: where it stopped. The result of the run repeats it. */
        public String stopped;
        /** Lists that are copied although automation already makes records in them, see DeepCloneEngine. */
        public String acceptAutomation;
        /** True when the template is the default an admin set for the object, and the request named none. */
        public Boolean templateIsDefault;
        /** What the plan has to say about a default template that could not be used. */
        public String templateNote;
    }

    /** One level of the tree: the records of one child relationship (or the root itself). */
    public class Node {
        public String path = '';
        public String objectName;
        public String parentField;
        public Integer depth = 0;
        public Boolean byDefault = false;
        public String filter;
        public List<Id> sourceIds = new List<Id>();
        /** Where the source records hang: one short hash for every LINK_GROUP of them, see linkHash. */
        public List<String> links = new List<String>();
        /** True when the list is copied although automation already made records in it. */
        public Boolean accepted = false;
    }

    public class Resolved {
        public Request request;
        public Id sourceId;
        public Id targetParentId;
        public String rootObject;
        public String rootName;
        public Integer copies = 1;
        public Integer total = 0;
        public List<Node> nodes = new List<Node>();
        public Set<Id> allSourceIds = new Set<Id>();
        /**
         * source record -> the record it hangs under in the plan. Filled when the plan is made; a background
         * part fills it from the records it has compared with Node.links. A copy only goes under that parent.
         */
        public Map<Id, Id> parentOf = new Map<Id, Id>();
        /** record Id and time of its last change, so a run notices edits made after the preview */
        public List<String> stamps = new List<String>();
        /** path of a level -> its lists the plan would copy, but that look empty or are closed to this user */
        public Map<String, List<Schema.ChildRelationship>> unseen = new Map<String, List<Schema.ChildRelationship>>();
        /** the request asked for everything below the record: every related list that holds records, at every level */
        public Boolean everything = false;
        /** everything was asked for, and a limit ended the walk before the end of the tree: which limit, and what helps */
        public String stoppedBy;
        public String stopAdvice;
        /** then: the lists that hold records and are not copied, and the lists of the plan it did not look below, or not at everything */
        public List<String> notReached = new List<String>();
        public List<String> notLookedBelow = new List<String>();
        /** lists that could not be checked for records */
        public List<String> unchecked = new List<String>();
        /** lists with records this user cannot see, or may not copy; and how many lists could not be checked for that */
        public List<String> hidden = new List<String>();
        public Integer unseenUnchecked = 0;
        /** checks a wide plan left no room for */
        public List<String> notChecked = new List<String>();
        /** child path (lower case) -> how many of its tasks are left to the copied emails they belong to */
        public Map<String, Integer> emailTasks = new Map<String, Integer>();
        /** child path (lower case) -> how many records of the list its condition leaves out */
        public Map<String, Integer> filteredOut = new Map<String, Integer>();
        /** names the request wanted left out that are no list of this plan: nothing was left out for them */
        public List<String> unplaced = new List<String>();
        /** lists that lead to records the plan already copies on another path, as the plan mentions them */
        public List<String> alsoReached = new List<String>();
        /** the objects whose lists the plan wanted and could copy, whether or not it found records in them */
        public Set<String> lookedFor = new Set<String>();
        /** lists (lower case) asked for at all levels: the same list again below each of its records */
        public Set<String> deepPaths = new Set<String>();
        /** child path -> the list it is a level of or hangs under, see canonical. Only for a plan with such lists. */
        public Map<String, String> canonOf = new Map<String, String>();
        /** below the depth limit: lists the plan would have copied that hold records, and those it could not count */
        public List<String> below = new List<String>();
        public List<String> belowUnknown = new List<String>();
        public List<String> errors = new List<String>();
        public List<String> warnings = new List<String>();
        /** facts worth a line, but nothing is wrong: copies that also hang on existing records */
        public List<String> alsoLinked = new List<String>();
        /** child paths left out because an admin never lets that object be copied: path (lower case) -> line */
        public Map<String, String> blockedPaths = new Map<String, String>();
        /** object name (lower case) -> field names (lower case) whose source value is never copied */
        public Map<String, Set<String>> neverByObject = new Map<String, Set<String>>();
        public List<String> available = new List<String>();
        /** child paths (lower case) the plan wants but that hold no records */
        public Set<String> emptyPaths = new Set<String>();
        /** child path (lower case) -> the path that copies some or all of its records, and how many */
        public Map<String, String> takenBy = new Map<String, String>();
        public Map<String, Integer> takenCount = new Map<String, Integer>();
        /** too large for one transaction: copied in parts by DeepCloneBackground */
        public Boolean background = false;
        /** queries a run of this plan needs to read the tree again, to judge whether the run fits the platform limits */
        public Integer walkQueries = 0;
        /** object name (lower case), or ROOT for the record itself -> field names (lower case) not to copy */
        public Map<String, Set<String>> clearByObject = new Map<String, Set<String>>();
        /** object name (lower case), or ROOT -> field name (lower case) -> raw value */
        public Map<String, Map<String, String>> setByObject = new Map<String, Map<String, String>>();
        public DateShift dateShift;
        /** The root may have different explicit overrides from children of the same type. */
        public Map<String, Set<String>> shiftFields = new Map<String, Set<String>>();
    }

    /** What can be copied on one object, for the running user. */
    public class ObjInfo {
        public String name;
        public Schema.SObjectType token;
        public Schema.DescribeSObjectResult d;
        public String nameField;
        public Boolean hasPersonAccounts = false;
        public List<String> copyFields = new List<String>();
        public List<String> autoCleared = new List<String>();
        public List<String> noAccess = new List<String>();
        /** lower-case field name -> describe, for every field this user may set on create */
        public Map<String, Schema.DescribeFieldResult> settable = new Map<String, Schema.DescribeFieldResult>();
    }

    /** Key for field rules written without an object: they apply to the record itself only. */
    public static final String ROOT = '@root';
    private static final String ALL_DATES = 'alldates';
    private static final Pattern OFFSET = Pattern.compile('[+-]\\d+[dmy]');

    // ---------------------------------------------------------------------------------------
    // Schema facts
    // ---------------------------------------------------------------------------------------

    private static final Set<String> AUDIT_FIELDS = new Set<String>{
        'id', 'createddate', 'createdbyid', 'lastmodifieddate', 'lastmodifiedbyid', 'systemmodstamp',
        'isdeleted', 'lastactivitydate', 'lastvieweddate', 'lastreferenceddate', 'masterrecordid'
    };

    /** Never copied: bookkeeping the platform writes itself. */
    private static final List<String> NEVER_SUFFIXES = new List<String>{
        'feed', 'history', 'share', 'changeevent', '__tag', '__votestat', '__viewstat',
        '__datacategoryselection', '__kav', '__ka'
    };
    private static final Set<String> NEVER_OBJECTS = new Set<String>{
        'entitysubscription', 'processinstance', 'processinstancehistory', 'topicassignment',
        'networkactivityaudit', 'collaborationgrouprecord', 'recordaction', 'recordactionhistory',
        'userrecordaccess', 'duplicaterecorditem', 'contentdistribution', 'flowrecordrelation',
        'emailmessagerelation', 'activityhistory', 'openactivity', 'lookedupfromactivity',
        'combinedattachment', 'attachedcontentdocument', 'attachedcontentnote', 'noteandattachment',
        'contentversion', 'feedcomment', 'feeditem', 'contentdocument', 'recordalert',
        'networkuserhistoryrecent', 'aiinsightvalue', 'airecordinsight', 'outgoingemail',
        'outgoingemailrelation', 'flowinterviewlog', 'flowexecutioneventmetric',
        // People who log in. A contact's portal user is no part of a copy of that contact.
        'user'
    };

    /**
     * One request may run 100 queries. The walk through the tree stops at the first number and the
     * checks around it at the second; what is left saves the job and reads the automation.
     */
    @TestVisible private static Integer walkBudget = 85;
    private static final Integer CHECK_BUDGET = 88;
    /** The most records of one list that one parent returns in a query for many lists. A longer list is read on its own. */
    private static final Integer MOST_PER_PARENT = 200;
    /** Of the 50,000 rows one request may read, what the walk leaves for the copy itself. */
    private static final Integer ROW_MARGIN = 10000;

    /** Copied only when the plan asks for them, even where the schema says "cannot exist alone". */
    private static final Set<String> OPT_IN_OBJECTS = new Set<String>{
        'contentdocumentlink', 'attachment', 'note', 'accountcontactrelation', 'accountteammember',
        'opportunityteammember', 'caseteammember', 'task', 'event', 'emailmessage'
    };

    /** Extra row filters a few standard objects need to be insertable at all. */
    public static String quirkFilter(String objectName, ObjInfo info) {
        String o = objectName.toLowerCase();
        if (o == 'contact' && info.hasPersonAccounts) { return 'IsPersonAccount = false'; }
        if (o == 'accountcontactrelation') { return 'IsDirect = false'; }
        if (o == 'task' || o == 'event') { return 'IsRecurrence = false'; }
        return null;
    }

    /** Objects Salesforce only lets you create in a draft status, whatever the source has. */
    public static Boolean startsAsDraft(String objectName) {
        return objectName.equalsIgnoreCase('Contract') || objectName.equalsIgnoreCase('Order');
    }

    /**
     * Fields that hold the same data twice: field -> the fields a new value for it replaces.
     * State/Country and their codes follow the same idea for every address, see replacedBy.
     */
    private static final Map<String, Set<String>> LINE_ITEM = new Map<String, Set<String>>{
        'pricebookentryid' => new Set<String>{ 'product2id' },
        'product2id' => new Set<String>{ 'pricebookentryid' },
        'totalprice' => new Set<String>{ 'unitprice' }
    };
    private static final Map<String, Map<String, Set<String>>> SAME_DATA = new Map<String, Map<String, Set<String>>>{
        'opportunitylineitem' => LINE_ITEM,
        'quotelineitem' => LINE_ITEM,
        'orderitem' => LINE_ITEM,
        'event' => new Map<String, Set<String>>{
            'startdatetime' => new Set<String>{ 'activitydate', 'activitydatetime', 'enddatetime' },
            'activitydatetime' => new Set<String>{ 'activitydate', 'startdatetime', 'enddatetime' },
            'activitydate' => new Set<String>{ 'startdatetime', 'activitydatetime', 'enddatetime' },
            'enddatetime' => new Set<String>{ 'durationinminutes' },
            'durationinminutes' => new Set<String>{ 'enddatetime' }
        }
    };
    /** Needed on every save, although the schema does not say so. */
    private static final Set<String> NEEDED = new Set<String>{
        'opportunitylineitem.pricebookentryid', 'opportunitylineitem.unitprice', 'quotelineitem.pricebookentryid',
        'quotelineitem.unitprice', 'orderitem.pricebookentryid', 'orderitem.unitprice',
        'event.startdatetime', 'event.durationinminutes'
    };
    private static final Pattern PLACE = Pattern.compile('(.*?)(state|country)(code)?(__s)?');
    private static final Pattern POINT = Pattern.compile('(.*?)(latitude|longitude)(__s)?');

    /** True when a new record cannot be saved without a value for this field. */
    private static Boolean isRequired(String objectKey, Schema.DescribeFieldResult fd) {
        return (!fd.isNillable() && !hasDefault(fd)) || NEEDED.contains(objectKey + '.' + fd.getName().toLowerCase());
    }

    /** True when one of these new values also fills this field (a duration follows from an end). */
    private static Boolean isGiven(ObjInfo i, Map<String, String> sets, String f) {
        if (sets == null) { return false; }
        for (String s : sets.keySet()) {
            if (s == f || (!s.contains('country') && replacedBy(i, s).contains(f))) { return true; }
        }
        return false;
    }

    /** The fields whose source value no longer fits once this field gets a new value. */
    public static Set<String> replacedBy(ObjInfo i, String f) {
        Set<String> out = new Set<String>();
        Map<String, Set<String>> pairs = SAME_DATA.get(i.name.toLowerCase());
        if (pairs != null && pairs.containsKey(f)) { out.addAll(pairs.get(f)); }
        Matcher m = PLACE.matcher(f);
        if (m.matches()) {
            String tail = m.group(4) == null ? '' : m.group(4);
            out.add(m.group(1) + m.group(2) + (m.group(3) == null ? 'code' : '') + tail);
            // Another country: the old state is not one of its states.
            if (m.group(2) == 'country') { out.addAll(new List<String>{ m.group(1) + 'state' + tail, m.group(1) + 'statecode' + tail }); }
        }
        return out;
    }

    /**
     * Every field to leave out so that the value of this one does not arrive another way: the
     * field itself, the parts of a compound field (Name, BillingAddress), and the fields that
     * hold the same data or cannot be saved without it. Empty when it cannot be left out.
     */
    private static Set<String> withLinked(ObjInfo i, String field) {
        Set<String> seen = new Set<String>();
        List<String> todo = new List<String>{ field };
        while (!todo.isEmpty()) {
            String f = todo.remove(0);
            if (seen.contains(f)) { continue; }
            seen.add(f);
            todo.addAll(new List<String>(replacedBy(i, f)));
            for (String part : i.settable.keySet()) {
                if (f.equalsIgnoreCase(i.settable.get(part).getCompoundFieldName())) { todo.add(part); }
            }
            Matcher point = POINT.matcher(f);
            if (point.matches()) {
                for (String part : new List<String>{ 'latitude', 'longitude', 'geocodeaccuracy' }) {
                    todo.add(point.group(1) + part + (point.group(3) == null ? '' : point.group(3)));
                }
            }
            // An order without an account takes the account of its contract.
            if (f == 'accountid' && i.name == 'Order') { todo.add('contractid'); }
        }
        seen.retainAll(i.settable.keySet());
        return seen;
    }

    /** True when Salesforce fills the field by itself if a new record does not mention it. */
    public static Boolean hasDefault(Schema.DescribeFieldResult fd) {
        if (fd.isDefaultedOnCreate()) { return true; }
        if (fd.getType() == Schema.DisplayType.PICKLIST) {
            for (Schema.PicklistEntry pe : fd.getPicklistValues()) {
                if (pe.isActive() && pe.isDefaultValue()) { return true; }
            }
        }
        return false;
    }

    /** Which records a plan covers, what each one hangs under and when each was last changed, as a short hash. */
    public static String fingerprint(Resolved r) {
        List<String> parts = new List<String>(r.stamps);
        for (Id i : r.allSourceIds) { parts.add(i); }
        for (Node n : r.nodes) { parts.addAll(n.links); }
        parts.sort();
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(String.join(parts, ','))));
    }

    /** How many records one hash in Node.links covers: one full part of a background copy. */
    public static final Integer LINK_GROUP = 200;

    /**
     * One group of a level's records as a short hash: each record with the record it hangs under. The
     * plan keeps these. A part of a background copy, minutes later, reads its group again and compares,
     * so a record that was moved to another parent in the meantime does not land under the wrong copy.
     */
    public static String linkHash(List<Id> ids, Integer groupNo, Map<Id, Id> parentOf) {
        String text = '';
        for (Integer i = groupNo * LINK_GROUP; i < ids.size() && i < (groupNo + 1) * LINK_GROUP; i++) {
            text += idText(ids[i]) + '>' + idText(parentOf.get(ids[i])) + ' ';
        }
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(text))).left(16);
    }

    /**
     * The same record is written with 15 or with 18 characters, depending on where its Id came from: one
     * read back from the saved work of a background job is written short, one from a query long. The
     * first 15 are the record, so only those are compared.
     */
    private static String idText(Id recordId) {
        return recordId == null ? '' : String.valueOf(recordId).left(15);
    }

    public static Boolean hasStamp(ObjInfo i) {
        return hasStamp(i.token);
    }

    private static Map<Schema.SObjectType, Boolean> stamped = new Map<Schema.SObjectType, Boolean>();

    /** Asked for every list of every level, so the answer for an object is kept. */
    private static Boolean hasStamp(Schema.SObjectType token) {
        if (!stamped.containsKey(token)) { stamped.put(token, token.getDescribe().fields.getMap().containsKey('lastmodifieddate')); }
        return stamped.get(token);
    }

    private static void stamp(Resolved r, ObjInfo i, SObject row) {
        if (hasStamp(i)) { r.stamps.add(row.Id + '@' + ((Datetime) row.get('LastModifiedDate')).getTime()); }
    }

    private static Boolean isNever(String objectName) {
        String o = objectName.toLowerCase();
        if (NEVER_OBJECTS.contains(o)) { return true; }
        for (String s : NEVER_SUFFIXES) {
            if (o.endsWith(s)) { return true; }
        }
        return false;
    }

    @TestVisible private static Map<String, ObjInfo> infoCache = new Map<String, ObjInfo>();

    /** Only for objects of the current plan: resolve and restore have loaded those. */
    public static ObjInfo info(String objectName) {
        return infoCache.get(objectName.toLowerCase());
    }

    public static ObjInfo info(Schema.SObjectType token) {
        Schema.DescribeSObjectResult d = token.getDescribe();
        String key = d.getName().toLowerCase();
        ObjInfo i = infoCache.get(key);
        if (i != null) { return i; }
        i = new ObjInfo();
        i.name = d.getName();
        i.token = token;
        i.d = d;
        Map<String, Schema.SObjectField> fieldMap = d.fields.getMap();
        i.hasPersonAccounts = fieldMap.containsKey('ispersonaccount');
        for (Schema.SObjectField f : fieldMap.values()) {
            Schema.DescribeFieldResult fd = f.getDescribe();
            String n = fd.getName();
            String lower = n.toLowerCase();
            if (fd.isNameField() && fd.isAccessible()) { i.nameField = n; }
            if (AUDIT_FIELDS.contains(lower)) { continue; }
            Schema.DisplayType t = fd.getType();
            if (t == Schema.DisplayType.ADDRESS || t == Schema.DisplayType.LOCATION) { continue; }
            if (fd.isCalculated() || fd.isAutoNumber()) { continue; }
            // Only custom fields are reported: a standard field that is not readable is usually a
            // feature that is switched off, not a permission the user is missing.
            if (!fd.isAccessible()) { if (fd.isCustom()) { i.noAccess.add(n); } continue; }
            if (!fd.isCreateable()) {
                // Read-only for this user. Of the standard fields only lost links are worth a line
                // (Case.AccountId); most others are filled in by Salesforce for everyone.
                if (fd.isCustom() || (t == Schema.DisplayType.REFERENCE && fd.isPermissionable() &&
                    !lower.endsWith('byid') && !lower.startsWith('root'))) { i.noAccess.add(n); }
                continue;
            }
            i.settable.put(lower, fd);
            // Data.com ID: must be unique, but the schema does not say so. Not worth a preview line.
            if (lower == 'jigsaw') { continue; }
            if (fd.isUnique() || fd.isExternalId()) { i.autoCleared.add(n); continue; }
            i.copyFields.add(n);
        }
        infoCache.put(key, i);
        return i;
    }

    // ---------------------------------------------------------------------------------------
    // Resolve
    // ---------------------------------------------------------------------------------------

    /**
     * @param withAvailable true for a preview: also report children that exist but are not included.
     */
    public static Resolved resolve(Request req, Boolean withAvailable) {
        Resolved r = new Resolved();
        r.request = req;
        Integer maxDepth = req.maxDepth == null ? 0 : req.maxDepth;
        Integer maxRecords = req.maxRecords == null ? 0 : req.maxRecords;
        r.copies = (req.copies == null || req.copies < 1) ? 1 : req.copies;

        // ---- the source record --------------------------------------------------------------
        r.sourceId = findId(req.sourceRecord);
        if (r.sourceId == null) {
            r.errors.add('No record Id found in "' + req.sourceRecord + '". Give the 15 or 18 character Id of the record to clone, or its Lightning URL.');
            return r;
        }
        ObjInfo rootInfo = info(r.sourceId.getSObjectType());
        r.rootObject = rootInfo.name;
        if (isNever(r.rootObject)) {
            r.errors.add(r.rootObject + ' records cannot be deep cloned: Salesforce keeps them itself.');
            return r;
        }
        if (maxDepth < 1) {
            r.errors.add('How many levels one clone may copy is not set. An admin sets the number in ' + SETTINGS_PLACE + '.');
        }
        if (maxRecords < 1) {
            r.errors.add('How many records one clone may create is not set. An admin sets the number in ' + SETTINGS_PLACE + '.');
        }
        if (req.maxLists == null || req.maxLists < 1) {
            r.errors.add('How many related lists one clone may copy is not set. An admin sets the number in ' + SETTINGS_PLACE + '.');
        }
        if (req.backgroundAbove == null || req.backgroundAbove < 0) {
            r.errors.add('From how many records a clone runs in the background is not set. An admin sets the number in ' + SETTINGS_PLACE + '.');
        }
        if (!r.errors.isEmpty()) { return r; }
        Set<String> neverObjects = parseList(req.neverCopyObjects);
        for (String o : neverObjects) {
            if (!objectExists(o)) { r.warnings.add('A clone rule names the object "' + o + '", which does not exist in this org.'); }
        }
        if (neverObjects.contains(r.rootObject.toLowerCase())) {
            r.errors.add(r.rootObject + ' records are never copied: an admin rule. It cannot be lifted in a request.');
            return r;
        }
        if (!rootInfo.d.isAccessible() || !rootInfo.d.isCreateable()) {
            r.errors.add('You do not have permission to read and create ' + r.rootObject + ' records.');
            return r;
        }
        List<SObject> rootRows = Database.queryWithBinds(
            'SELECT Id' + (rootInfo.nameField != null ? ', ' + rootInfo.nameField : '') + (hasStamp(rootInfo) ? ', LastModifiedDate' : '') +
            ' FROM ' + r.rootObject + ' WHERE Id = :recordId',
            new Map<String, Object>{ 'recordId' => r.sourceId }, AccessLevel.USER_MODE);
        if (rootRows.isEmpty()) {
            r.errors.add('Record ' + r.sourceId + ' was not found, or you do not have access to it.');
            return r;
        }
        r.rootName = rootInfo.nameField == null ? null : String.valueOf(rootRows[0].get(rootInfo.nameField));

        // ---- optional: clone the children into an existing record ---------------------------
        if (String.isNotBlank(req.targetParent)) {
            r.targetParentId = findId(req.targetParent);
            if (r.targetParentId == null) {
                r.errors.add('No record Id found in targetParent "' + req.targetParent + '".');
                return r;
            }
            if (r.targetParentId.getSObjectType() != r.sourceId.getSObjectType()) {
                r.errors.add('targetParent must be a ' + r.rootObject + ' record, the same object as the source.');
                return r;
            }
            if (r.targetParentId == r.sourceId) {
                r.errors.add('targetParent is the source record itself. Leave targetParent empty to make a full copy.');
                return r;
            }
            Integer found = Database.countQueryWithBinds(
                'SELECT COUNT() FROM ' + r.rootObject + ' WHERE Id = :recordId',
                new Map<String, Object>{ 'recordId' => r.targetParentId }, AccessLevel.USER_MODE);
            if (found == 0) {
                r.errors.add('Target record ' + r.targetParentId + ' was not found, or you do not have access to it.');
                return r;
            }
        }

        if (r.targetParentId == null) { stamp(r, rootInfo, rootRows[0]); }

        // ---- the plan's lists ---------------------------------------------------------------
        Set<String> include = parseList(req.includeChildren);
        Set<String> exclude = parseList(req.excludeChildren);
        Boolean noDefaults = exclude.contains('all') || exclude.contains('*') || req.exactLists == true;
        exclude.remove('all');
        exclude.remove('*');
        // A name that carries a condition (Cases[Status='Closed']) is no list. Left in, the plan would be
        // made without what the request asked for. So it is refused, with the place where a condition goes.
        refuseConditions(r, 'includeChildren', include);
        refuseConditions(r, 'excludeChildren', exclude);
        Map<String, String> filters = parsePairs(req.childFilters, 'childFilters', r.errors);
        // A star after a name asks for that list at all levels: the same list again below each of its records.
        Set<String> deep = r.deepPaths;
        for (String p : new List<String>(include)) {
            if (p == '*' || !p.contains('*')) { continue; }
            include.remove(p);
            include.add(unstar(p));
            include.addAll(starred(p));
            deep.addAll(starred(p));
        }
        // The run of a plan that asked for everything: the lists the preview named, and no other.
        Set<String> only = req.exactLists == true ? new Set<String>(include) : null;
        for (String p : new List<String>(exclude)) {
            if (p.contains('*')) { exclude.remove(p); exclude.add(unstar(p)); }
        }
        for (String p : new List<String>(filters.keySet())) {
            if (!p.contains('*')) { continue; }
            if (filters.containsKey(unstar(p))) { r.errors.add('childFilters names "' + show(unstar(p)) + '" twice.'); }
            filters.put(unstar(p), filters.remove(p));
            deep.addAll(starred(p));
        }
        // A condition on a list only makes sense when that list is copied.
        Set<String> fromFilters = new Set<String>();
        for (String p : filters.keySet()) {
            if (exclude.contains(p)) { continue; }
            String prefix = '';
            for (String part : p.split('\\.')) {
                prefix += (prefix == '' ? '' : '.') + part;
                if (include.add(prefix)) { fromFilters.add(prefix); }
            }
        }
        for (String p : include) {
            if (exclude.contains(p)) { r.errors.add('"' + show(p) + '" is in both includeChildren and excludeChildren. Keep it in one of them.'); }
        }
        Set<String> knownPaths = new Set<String>();
        Set<String> usedPaths = new Set<String>();
        Set<String> wantedPaths = new Set<String>();
        Set<String> rootRels = new Set<String>();
        // Leaving out one path leaves out that kind of record: the same contact roles hang under the
        // contacts and under the opportunities, and must not come back through the other path.
        Set<String> unwantedObjects = new Set<String>();
        for (String p : exclude) {
            Schema.SObjectType t = objectAt(rootInfo.token, p);
            if (t != null) { unwantedObjects.add(t.getDescribe().getName()); }
        }
        // People say "contact roles", not OpportunityContactRoles: a name the record itself does not have
        // leaves out every default list whose name ends with it.
        Map<String, String> endings = new Map<String, String>();
        for (String p : exclude) {
            if (!p.contains('.') && p.length() > 4 && !hasRelationship(rootInfo, p)) { endings.put(ending(p), p); }
        }
        // Everything below the record: at every level, every list that holds records and may be copied.
        r.everything = include.contains('all') || include.contains('*');
        include.remove('all');
        include.remove('*');
        if (r.everything && noDefaults) {
            r.errors.add('includeChildren asks for everything and excludeChildren leaves out everything. Keep "all" in one of them.');
        }
        // With everything asked for, a condition on a list holds for every list that leads to that kind of
        // record and has no condition of its own: the same case hangs under the account and under its
        // contact, and must not come back through the other list. The run of such a plan has its lists by
        // name, and reads them the same way.
        Map<String, List<String>> kindFilters = (r.everything || req.exactLists == true) && !filters.isEmpty() ?
            new Map<String, List<String>>() : null;
        if (kindFilters != null) {
            for (String p : filters.keySet()) { addKindFilter(kindFilters, objectAt(rootInfo.token, p), filters.get(p)); }
        }

        // ---- walk the tree, level by level --------------------------------------------------
        Node root = new Node();
        root.objectName = r.rootObject;
        root.sourceIds.add(r.sourceId);
        r.nodes.add(root);
        r.allSourceIds.add(r.sourceId);
        r.total = r.targetParentId == null ? 1 : 0;
        Boolean overCap = r.total * r.copies > maxRecords;
        // The walk ends early when the queries or rows of this request are used up, or at the list limit.
        Boolean tooWide = false;
        Boolean tooMany = false;
        Set<String> derivedFilters = new Set<String>();
        // A preview also looks for what this user cannot see or may not copy. Nothing is closed to an admin.
        Boolean lookForClosed = withAvailable && !modifiesAllData();
        // A preview: the lists of each level that are not copied, by the path of the level.
        Map<String, List<Look>> others = new Map<String, List<Look>>();
        Integer directReads = 0;
        Integer stoppedAt = 0;

        for (Integer n = 0; n < r.nodes.size() && !overCap && !tooWide && !tooMany; n++) {
            Node parent = r.nodes[n];
            stoppedAt = n;
            if (parent.sourceIds.isEmpty()) { continue; }
            ObjInfo parentInfo = info(parent.objectName);
            if (parent.depth >= maxDepth) {
                // The depth limit ends the walk here. For a preview, what the plan would have copied further
                // down is counted, so that the plan says what it leaves out.
                if (withAvailable) { lookBelow(r, parent, parentInfo, include, exclude, endings.keySet(), noDefaults, neverObjects, unwantedObjects); }
                continue;
            }
            List<Schema.ChildRelationship> toCopy = new List<Schema.ChildRelationship>();
            List<Look> rest = new List<Look>();
            Set<String> askedRels = new Set<String>();
            Set<String> relSeen = new Set<String>();

            // ---- sort this object's child relationships: copied, or not included ----------------
            for (Schema.ChildRelationship cr : parentInfo.d.getChildRelationships()) {
                String rel = cr.getRelationshipName();
                if (rel == null || cr.isDeprecatedAndHidden() || relSeen.contains(rel.toLowerCase())) { continue; }
                relSeen.add(rel.toLowerCase());
                Schema.DescribeSObjectResult cd = cr.getChildSObject().getDescribe();
                String childName = cd.getName();
                if (isNever(childName)) { continue; }
                String path = parent.path == '' ? rel : parent.path + '.' + rel;
                String key = path.toLowerCase();
                knownPaths.add(path);
                if (parent.depth == 0) { rootRels.add(key); }
                // A nested relationship may be named alone (OpportunityContactRoles): it then means
                // that relationship at any level, unless the record itself has one of that name.
                String bare = rel.toLowerCase();
                if (parent.depth > 0 && !rootRels.contains(bare)) {
                    if (include.contains(bare)) { include.add(key); usedPaths.add(bare); }
                    if (exclude.contains(bare)) { exclude.add(key); usedPaths.add(bare); }
                    if (filters.containsKey(bare) && !filters.containsKey(key)) {
                        filters.put(key, filters.get(bare));
                        usedPaths.add('filter:' + bare);
                    }
                    if (deep.contains(bare)) { deep.add(key); }
                }
                // A list asked for at all levels goes on below its own records. What the request says about
                // that list, or about a list below it, holds at every level of it.
                String canon = canonical(key, deep);
                if (canon != key) {
                    if (exclude.contains(canon)) { exclude.add(key); }
                    if (include.contains(canon) && !exclude.contains(key)) { include.add(key); }
                    if (filters.containsKey(canon) && !filters.containsKey(key) && !exclude.contains(key)) {
                        filters.put(key, filters.get(canon));
                        derivedFilters.add(key);
                    }
                }
                // A list that is named alone is known as a kind of record only where the walk meets it.
                if (kindFilters != null && filters.containsKey(key) && !derivedFilters.contains(key)) {
                    addKindFilter(kindFilters, cr.getChildSObject(), filters.get(key));
                }

                for (String e : endings.keySet()) {
                    if (ending(bare).endsWith(e) && !include.contains(key)) { exclude.add(key); usedPaths.add(endings.get(e)); }
                }

                Schema.DescribeFieldResult fd = cr.getField().getDescribe();
                Boolean detail = isDefaultChild(cr, unwantedObjects);
                // With everything asked for, every list comes along that the request does not leave out.
                Boolean isDefault = r.everything ? !unwantedObjects.contains(childName) : detail;
                Boolean asked = include.contains(key);
                Boolean canCopy = isCopyable(cr);
                if (neverObjects.contains(childName.toLowerCase())) {
                    knownPaths.remove(path);
                    if (asked) { usedPaths.add(key); }
                    if (asked || (!r.everything && detail && !noDefaults && !exclude.contains(key))) {
                        r.blockedPaths.put(key, show(path) + ' (' + childName + '): never copied');
                    } else if (isDefault && !noDefaults && !exclude.contains(key) && canCopy) {
                        // Everything: an admin rule is only worth a line for a list that holds records.
                        Look ruled = new Look(cr, false);
                        ruled.blocked = true;
                        rest.add(ruled);
                    }
                    continue;
                }
                Boolean wanted = (asked || (isDefault && !noDefaults)) && !exclude.contains(key) && (only == null || only.contains(key));
                if (asked || exclude.contains(key)) { usedPaths.add(key); }

                if (!wanted) {
                    if (canCopy) { rest.add(new Look(cr, false)); }
                    continue;
                }
                if (!canCopy) {
                    if (asked) {
                        r.errors.add(show(path) + ' (' + childName + ') cannot be copied: ' + (cd.isCreateable() && cd.isAccessible() && !fd.isCreateable() ?
                            'you are not allowed to set ' + childName + ' > ' + fd.getName() + ', which links it to its parent.' :
                            'the object cannot be created, or you do not have access to it.'));
                    } else if (lookForClosed && (!r.everything || cd.isCustom() || cd.isSearchable())) {
                        // Wanted, but closed to this user. History, shares and the like are not searchable, and no news.
                        addUnseen(r, parent, cr);
                    }
                    continue;
                }
                toCopy.add(cr);
                wantedPaths.add(key);
                r.lookedFor.add(childName);
                if (asked) { askedRels.add(rel); }
            }
            if (withAvailable && !rest.isEmpty()) { others.put(parent.path, rest); }

            // ---- one query reads up to 20 lists of this level -----------------------------------
            Lists lists = new Lists();
            List<Look> looks = new List<Look>();
            for (Schema.ChildRelationship cr : toCopy) {
                String rel = cr.getRelationshipName();
                String key = (parent.path == '' ? rel : parent.path + '.' + rel).toLowerCase();
                List<String> ofKind = kindFilters == null ? null : kindFilters.get(cr.getChildSObject().getDescribe().getName());
                if (ofKind != null && !filters.containsKey(key)) {
                    filters.put(key, allOf(ofKind));
                    derivedFilters.add(key);
                }
                // A list with a condition is read on its own, so that a mistake in the condition is found as one.
                if (filters.containsKey(key)) {
                    lists.alone.add(rel);
                } else {
                    looks.add(new Look(cr, true));
                }
            }
            readLists(parent, looks, lists);
            r.walkQueries += lists.queries;
            Map<String, Object> allParents = new Map<String, Object>{ 'ids' => parent.sourceIds };

            // ---- take the records of the lists that are copied ----------------------------------
            for (Integer c = 0; c < toCopy.size(); c++) {
                Schema.ChildRelationship cr = toCopy[c];
                String rel = cr.getRelationshipName();
                Boolean asked = askedRels.contains(rel);
                String path = parent.path == '' ? rel : parent.path + '.' + rel;
                String key = path.toLowerCase();
                String childName = cr.getChildSObject().getDescribe().getName();
                Boolean alone = lists.alone.contains(rel);
                Boolean noRoom = lists.unknown.contains(rel);
                List<SObject> rows = alone || noRoom ? null : lists.rows.get(rel);
                if (rows == null && !alone && !noRoom) {
                    // Nothing here that this user can see.
                    rows = new List<SObject>();
                    if (!asked) {
                        r.emptyPaths.add(key);
                        if (lookForClosed) { addUnseen(r, parent, cr); }
                        continue;
                    }
                }

                ObjInfo childInfo = info(cr.getChildSObject());
                Node child = new Node();
                child.path = path;
                child.objectName = childName;
                child.parentField = cr.getField().getDescribe().getName();
                child.depth = parent.depth + 1;
                child.byDefault = !asked;
                child.filter = filters.get(key);
                if (filters.containsKey(key)) { usedPaths.add('filter:' + key); }

                if (rows == null) {
                    // This list is read on its own. Room for it and a margin: a broken limit cannot be caught,
                    // it would end the request.
                    if (noRoom || Limits.getQueries() >= walkBudget || cpuSpent() ||
                        Limits.getQueryRows() + maxRecords > Limits.getLimitQueryRows() - 2000) {
                        tooWide = true;
                        if (r.everything) { leaveRest(r, parent, toCopy, c, lists); }
                        break;
                    }
                    String q = 'SELECT Id, ' + child.parentField + (hasStamp(childInfo) ? ', LastModifiedDate' : '') + ' FROM ' + childName + ' WHERE ' + child.parentField + ' IN :ids';
                    String quirk = quirkFilter(childName, childInfo);
                    if (quirk != null) { q += ' AND ' + quirk; }
                    if (child.filter != null) { q += ' AND (' + child.filter + ')'; }
                    q += ' ORDER BY Id LIMIT ' + (maxRecords + 1);
                    // A run reads the lists of the plan and no others: the lists that only this walk had no subquery left for cost it nothing.
                    if (!lists.spilled.contains(rel)) { directReads++; }
                    try {
                        rows = Database.queryWithBinds(q, allParents, AccessLevel.USER_MODE);
                    } catch (Exception e) {
                        if (child.filter != null) {
                            r.errors.add('The filter for ' + show(path) + ' is not valid: ' + e.getMessage());
                        } else if (asked) {
                            r.errors.add(show(path) + ' could not be read: ' + e.getMessage());
                        } else if (r.everything) {
                            r.unchecked.add(show(path) + ' (' + childName + '): could not be read, ' + e.getMessage());
                        } else {
                            r.warnings.add(show(path) + ' (' + childName + ') is copied by default, but could not be read and is NOT copied: ' + e.getMessage());
                        }
                        continue;
                    }
                    if (rows.size() > maxRecords) { overCap = true; }
                    lists.rows.put(rel, rows);
                }

                // A record that two paths lead to is copied once, on the first path.
                List<SObject> fresh = new List<SObject>();
                for (SObject row : rows) {
                    if (!r.allSourceIds.contains(row.Id)) { fresh.add(row); continue; }
                    if (!r.takenCount.containsKey(key)) { r.takenBy.put(key, pathOf(r, row.Id)); }
                    bump(r.takenCount, key, 1);
                }
                if (fresh.isEmpty()) { r.emptyPaths.add(key); }
                // A list that leads to records the plan already has is named once, below the lists of the plan.
                String again = !r.takenCount.containsKey(key) ? null :
                    show(path) + ' (' + r.takenCount.get(key) + ', in the plan ' + takenWhere(r, key) + ')';
                // An empty list that was asked for by name is a line of the plan, with the reason. A further
                // level of a list is not, and neither is a list that only holds records the plan already has.
                if (fresh.isEmpty() && (!asked || canonical(key, deep) != key)) {
                    if (again != null) { r.alsoReached.add(again); }
                    continue;
                }
                if (req.maxLists != null && r.nodes.size() - 1 >= req.maxLists) {
                    tooMany = true;
                    if (r.everything) { leaveRest(r, parent, toCopy, c, lists); }
                    break;
                }
                if (again != null && !fresh.isEmpty()) { r.alsoReached.add(again); }
                for (SObject row : fresh) {
                    r.allSourceIds.add(row.Id);
                    child.sourceIds.add(row.Id);
                    r.parentOf.put(row.Id, (Id) row.get(child.parentField));
                    stamp(r, childInfo, row);
                }
                // One order, whichever way the list was read: a run must find the plan its preview made.
                child.sourceIds.sort();
                r.total += child.sourceIds.size();
                r.nodes.add(child);
                if (!deep.isEmpty()) { r.canonOf.put(path, canonical(path, deep)); }
                if (r.total * r.copies > maxRecords) { overCap = true; }
                if (overCap) { break; }
            }
        }

        // Everything was asked for and a limit ended the walk: the plan holds what was read, and says where it stops.
        if (r.everything && (tooWide || tooMany)) {
            r.stoppedBy = tooMany ? 'the limit of ' + req.maxLists + ' related lists for one clone' :
                'the most that Salesforce lets one request read';
            // Which lists can go is the user's choice. Said so, because a model that reads this picks some itself.
            r.stopAdvice = tooMany ? 'It copies more when the user names lists of the plan to leave out, or when an admin raises that limit in ' + SETTINGS_PLACE + '.' :
                'One plan cannot look further than this, and a second plan cannot go on from it. It reaches further when the user names lists of the plan to leave out.';
            for (Integer i = stoppedAt + 1; i < r.nodes.size(); i++) {
                if (!r.nodes[i].sourceIds.isEmpty() && hasLists(r.nodes[i].objectName)) { r.notLookedBelow.add(show(r.nodes[i].path)); }
            }
            // The job keeps it: the copy of a part must not say done as if it were everything.
            req.stopped = stopLine(r);
        }
        Boolean complete = !overCap && (r.everything || (!tooWide && !tooMany));
        if (complete) {
            if (r.everything) {
                // The saved plan names the lists, so the run copies what the user has seen: these and no other.
                // The run reads them with one query for every 20 lists of a level.
                Set<String> paths = new Set<String>();
                Map<String, Integer> listsUnder = new Map<String, Integer>();
                for (Node x : r.nodes) {
                    if (x.depth == 0) { continue; }
                    paths.add(x.path.toLowerCase());
                    bump(listsUnder, x.path.contains('.') ? x.path.substringBeforeLast('.') : '', 1);
                }
                if (req.includeAsked == null) { req.includeAsked = req.includeChildren; }
                req.includeChildren = joinPaths(paths, deep);
                req.exactLists = true;
                r.walkQueries = 0;
                for (Integer count : listsUnder.values()) { r.walkQueries += (count + 19) / 20; }
            }
            // A list that is read on its own is read that way again.
            r.walkQueries += directReads;
            if (dropTasksOfEmails(r)) { r.walkQueries++; }
            for (Node x : r.nodes) {
                for (Integer g = 0; x.depth > 0 && g * LINK_GROUP < x.sourceIds.size(); g++) { x.links.add(linkHash(x.sourceIds, g, r.parentOf)); }
            }
            orderByLinks(r);
            // The plan has its records. What is left of the request goes to what the plan does not copy.
            if (withAvailable) {
                lookAtOthers(r, others);
                countLeftOut(r);
            }
        }

        // The run repeats this walk. Then, for each level, it looks whether the list is still empty under
        // the new records and reads the level once. Keep a margin for automation, or let the background
        // give each level a transaction of its own.
        r.background = (req.backgroundAbove != null && r.total * r.copies > req.backgroundAbove) ||
            r.walkQueries + 2 * r.nodes.size() > 75;
        if (tooWide && !r.everything) {
            r.errors.add('This plan covers too many related lists and records to work out in one go (Salesforce allows 100 queries and 50,000 rows in one run). Leave some out with excludeChildren, or clone in two steps with targetParent.');
        }

        if (tooMany && !r.everything) {
            r.errors.add('This plan covers more than ' + req.maxLists + ' related lists, the limit for one clone' +
                (deep.isEmpty() ? '' : ' (every level of a list that is copied at all levels counts as one)') +
                '. Leave some out with excludeChildren, or clone in two steps with targetParent. An admin can raise the limit in ' + SETTINGS_PLACE + '.');
        }

        if (overCap) {
            r.errors.add('This tree is larger than the limit of ' + maxRecords + ' records for one clone' +
                (r.copies > 1 ? ' (' + r.copies + ' copies)' : '') +
                '. Narrow it with excludeChildren or childFilters. ' + (maxRecords >= DeepCloneBackground.MAX_RECORDS ?
                    'That is the most one clone can copy.' : 'An admin can raise the limit in ' + SETTINGS_PLACE + '.'));
        }

        // ---- every name the plan used must exist --------------------------------------------
        if (complete) {
            for (String p : include) {
                if (!usedPaths.contains(p)) { explainUnused(r, fromFilters.contains(p) ? 'childFilters' : 'includeChildren', p, knownPaths, wantedPaths, maxDepth); }
            }
            for (String p : exclude) {
                // Leaving out something that is not copied anyway is harmless, a wrong name is not.
                if (usedPaths.contains(p) || objectAt(rootInfo.token, p) != null) { continue; }
                String problem = unknownPath('excludeChildren', p, knownPaths);
                if (problem.contains('Did you mean')) {
                    r.errors.add(problem);
                } else {
                    r.unplaced.add(show(p));
                    r.warnings.add('"' + show(p) + '" was to be left out, but nothing in this plan has that name.');
                }
            }
            warnAboutLookalikes(r);
            warnAboutSecondPaths(r, include, wantedPaths);
            for (String p : filters.keySet()) {
                if (usedPaths.contains('filter:' + p) || r.emptyPaths.contains(p) || include.contains(p) || derivedFilters.contains(p)) { continue; }
                // Left out as a whole and copied in part: the request has to say which. A guess would copy
                // what was to stay out, or leave out what was wanted.
                r.errors.add(exclude.contains(p) ?
                    '"' + show(p) + '" is in excludeChildren, which leaves out the whole list, and has a condition in childFilters, which ' +
                    'copies the records of the list that meet it. It cannot be both. To copy only some of its records, take it out of ' +
                    'excludeChildren and keep the condition. To leave out the whole list, drop the condition.' :
                    'childFilters names "' + show(p) + '", which is not one of the child paths being copied.');
            }
            // A list named alone became known as a kind of record after another list of that kind was read.
            for (Node x : r.nodes) {
                if (kindFilters == null || x.depth == 0 || x.filter != null || !kindFilters.containsKey(x.objectName)) { continue; }
                r.errors.add('"' + show(x.path) + '" also holds ' + x.objectName + ' records, and their condition names a list further down. ' +
                    'Give this list the condition too: add ' + show(x.path) + '=' + allOf(kindFilters.get(x.objectName)) + ' to childFilters.');
            }
            noteLevels(r, rootInfo, maxDepth);
            markAccepted(r, rootInfo, knownPaths, rootRels);
        }
        if (String.isNotBlank(req.templateNote)) { r.warnings.add(req.templateNote); }

        resolveFieldRules(r);

        // What is NOT copied comes first. The other checks take the queries that are left, and say so when there are none.
        if (withAvailable && complete) {
            if (lookForClosed) { warnAboutUnseen(r); }
            warnAboutOutsideParents(r);
            warnAboutContracts(r);
            warnAboutWonDeals(r);
            warnAboutDuplicates(r);
            if (!r.notChecked.isEmpty()) {
                r.warnings.add('This plan is wide, and no room was left to check: ' + String.join(r.notChecked, ', ') + '.');
            }
        }
        return r;
    }

    /**
     * A true detail: required parent, deleted with it, and the field points at this one object only (a
     * field that can point at many objects is bookkeeping or activity).
     */
    private static Boolean isDefaultChild(Schema.ChildRelationship cr, Set<String> unwantedObjects) {
        Schema.DescribeFieldResult fd = cr.getField().getDescribe();
        String childName = cr.getChildSObject().getDescribe().getName();
        return cr.isCascadeDelete() && !fd.isNillable() && fd.getReferenceTo().size() == 1 &&
            !OPT_IN_OBJECTS.contains(childName.toLowerCase()) && !unwantedObjects.contains(childName);
    }

    private static Boolean isCopyable(Schema.ChildRelationship cr) {
        Schema.DescribeSObjectResult cd = cr.getChildSObject().getDescribe();
        return cd.isAccessible() && cd.isQueryable() && cd.isCreateable() && cr.getField().getDescribe().isCreateable();
    }

    // ---------------------------------------------------------------------------------------
    // All levels: a list that goes on below its own records
    // ---------------------------------------------------------------------------------------

    /**
     * Sub-cases hang under cases, child accounts under accounts. A star after the name of such a list
     * (Cases*) asks for it at all levels: the same list again below each of its records, as deep as the
     * records go. The depth limit and the record limit hold as for any other plan.
     *
     * All its levels are one list. So a level answers to the path of the first one, and a list below a
     * level to the path below the first one: cases.cases.cases -> cases, cases.cases.tasks -> cases.tasks.
     */
    private static String canonical(String path, Set<String> deep) {
        if (deep.isEmpty()) { return path; }
        String out = '';
        String last = '';
        for (String part : path.split('\\.')) {
            if (out != '' && deep.contains(out.toLowerCase()) && part.equalsIgnoreCase(last)) { continue; }
            out += (out == '' ? '' : '.') + part;
            last = part;
        }
        return out;
    }

    /** The lists of a path that carry a star: a.b*.c -> a.b */
    private static Set<String> starred(String path) {
        Set<String> out = new Set<String>();
        String prefix = '';
        for (String part : path.split('\\.')) {
            prefix += (prefix == '' ? '' : '.') + part.remove('*').trim();
            if (part.contains('*')) { out.add(prefix); }
        }
        return out;
    }

    private static String unstar(String path) {
        return path.replaceAll('\\s*\\*', '');
    }

    /** One more condition that a kind of record must meet. */
    private static void addKindFilter(Map<String, List<String>> byKind, Schema.SObjectType kind, String condition) {
        if (kind == null) { return; }
        String name = kind.getDescribe().getName();
        if (!byKind.containsKey(name)) { byKind.put(name, new List<String>()); }
        if (!byKind.get(name).contains(condition)) { byKind.get(name).add(condition); }
    }

    /** The conditions of a kind of record as one. */
    private static String allOf(List<String> conditions) {
        return conditions.size() == 1 ? conditions[0] : '(' + String.join(conditions, ') AND (') + ')';
    }

    /**
     * A preview says how many records of a list its condition leaves out, so that nobody has to guess the
     * number. One query for each list with a condition, from the queries the walk has left.
     */
    private static void countLeftOut(Resolved r) {
        Map<String, Node> byPath = new Map<String, Node>();
        for (Node n : r.nodes) { byPath.put(n.path, n); }
        for (Node n : r.nodes) {
            if (n.filter == null || !room(r, 'how many records the conditions leave out')) { continue; }
            String key = n.path.toLowerCase();
            String quirk = quirkFilter(n.objectName, info(n.objectName));
            Integer inList = Database.countQueryWithBinds(
                'SELECT COUNT() FROM ' + n.objectName + ' WHERE ' + n.parentField + ' IN :ids' + (quirk != null ? ' AND ' + quirk : ''),
                new Map<String, Object>{ 'ids' => byPath.get(n.path.contains('.') ? n.path.substringBeforeLast('.') : '').sourceIds },
                AccessLevel.USER_MODE);
            r.filteredOut.put(key, inList - n.sourceIds.size() - (r.takenCount.containsKey(key) ? r.takenCount.get(key) : 0));
        }
    }

    /** The names of a plan as text, with the star of a list that was asked for at all levels. */
    private static String joinPaths(Set<String> paths, Set<String> deep) {
        List<String> out = new List<String>();
        for (String p : paths) { out.add(p + (deep.contains(p) ? '*' : '')); }
        return String.join(out, ', ');
    }

    /**
     * The depth limit ends the walk at this level. The lists below it that the plan would have copied, by
     * default or as a further level of a list, are only counted: the plan names the ones that hold records
     * instead of leaving them out without a word. With everything asked for, the lists the request leaves
     * out are counted too, as on every other level.
     */
    private static void lookBelow(Resolved r, Node parent, ObjInfo parentInfo, Set<String> include, Set<String> exclude,
                                  Set<String> endings, Boolean noDefaults, Set<String> neverObjects, Set<String> unwantedObjects) {
        List<Look> looks = new List<Look>();
        Set<String> wantedRels = new Set<String>();
        Set<String> seen = new Set<String>();
        for (Schema.ChildRelationship cr : parentInfo.d.getChildRelationships()) {
            String rel = cr.getRelationshipName();
            if (rel == null || cr.isDeprecatedAndHidden() || !seen.add(rel.toLowerCase())) { continue; }
            String childName = cr.getChildSObject().getDescribe().getName();
            if (isNever(childName) || neverObjects.contains(childName.toLowerCase()) || !isCopyable(cr)) { continue; }
            String key = (parent.path == '' ? rel : parent.path + '.' + rel).toLowerCase();
            String canon = canonical(key, r.deepPaths);
            Boolean leftOut = exclude.contains(key) || exclude.contains(canon);
            for (String e : endings) { if (ending(rel).endsWith(e)) { leftOut = true; } }
            Boolean wanted = (canon != key && include.contains(canon)) || (isDefaultChild(cr, unwantedObjects) && !noDefaults) ||
                (r.everything && !unwantedObjects.contains(childName));
            if (wanted && !leftOut) { wantedRels.add(rel); }
            if (r.everything || wantedRels.contains(rel)) { looks.add(new Look(cr, false)); }
        }
        Lists lists = new Lists();
        readLists(parent, looks, lists);
        for (Look l : looks) {
            String name = show(canonical(parent.path == '' ? l.rel : parent.path + '.' + l.rel, r.deepPaths)) +
                ' (' + l.cr.getChildSObject().getDescribe().getName() + ')';
            Boolean wanted = wantedRels.contains(l.rel);
            if (lists.counts.containsKey(l.rel)) { addOnce(wanted ? r.below : r.available, wanted ? name : name + ': has records'); }
            if (lists.unknown.contains(l.rel)) { addOnce(wanted ? r.belowUnknown : r.unchecked, name); }
        }
    }

    /** What the plan says about a star that has no effect, and about what lies below the depth limit. */
    private static void noteLevels(Resolved r, ObjInfo rootInfo, Integer maxDepth) {
        for (String d : r.deepPaths) {
            Schema.SObjectType t = objectAt(rootInfo.token, d);
            if (t != null && objectAt(t, d.contains('.') ? d.substringAfterLast('.') : d) == null) {
                r.warnings.add('"' + show(d) + '" was asked for at all levels, but ' + t.getDescribe().getName() +
                    ' records have no list of that name below them. One level is copied.');
            }
        }
        String stops = 'This plan stops ' + maxDepth + (maxDepth == 1 ? ' level' : ' levels') + ' below the record, the limit for one clone. ';
        if (!r.below.isEmpty()) {
            r.warnings.add(stops + 'These lists hold records further down, and those are NOT copied: ' + String.join(r.below, ', ') +
                '. An admin can raise the limit in ' + SETTINGS_PLACE + '.');
        }
        if (!r.belowUnknown.isEmpty()) {
            r.warnings.add(stops + 'Whether these lists hold records further down could not be checked. If they do, those are NOT copied: ' +
                String.join(r.belowUnknown, ', ') + '.');
        }
    }

    /**
     * Marks the lists that are copied although automation already makes records in them (acceptAutomation),
     * see DeepCloneEngine. A name fits a list by its path, by the path of the list it is a level of, or,
     * for a nested list, by its own name alone.
     */
    private static void markAccepted(Resolved r, ObjInfo rootInfo, Set<String> knownPaths, Set<String> rootRels) {
        Set<String> names = new Set<String>();
        for (String a : parseList(r.request.acceptAutomation)) { names.add(unstar(a)); }
        if (names.isEmpty()) { return; }
        for (Node n : r.nodes) {
            if (n.depth == 0) { continue; }
            String key = n.path.toLowerCase();
            String last = key.contains('.') ? key.substringAfterLast('.') : key;
            n.accepted = names.contains(key) || names.contains(canonical(key, r.deepPaths)) ||
                (n.depth > 1 && !rootRels.contains(last) && names.contains(last));
        }
        // A list this record does not have is no mistake: a template names lists for every record of its
        // object. A name that is no list at all is one.
        for (String name : names) {
            Boolean known = objectAt(rootInfo.token, name) != null;
            for (String k : knownPaths) { if (k.toLowerCase().endsWith('.' + name)) { known = true; } }
            if (!known) { r.warnings.add('acceptAutomation names "' + show(name) + '", which is not a child relationship path of the records being copied.'); }
        }
    }

    /** The last part of a path without what people leave out: contacts.opportunitycontactroles -> opportunitycontactroles. */
    private static String ending(String path) {
        return (path.contains('.') ? path.substringAfterLast('.') : path).toLowerCase().deleteWhitespace().removeEnd('__r');
    }

    private static String pathOf(Resolved r, Id recordId) {
        for (Node n : r.nodes) { if (n.sourceIds.contains(recordId)) { return n.path; } }
        return '';
    }

    /**
     * A record that two paths lead to is copied once, through the first. A list that was asked for only
     * under the second path would be left out for it without a word, so the plan says which path to use.
     */
    private static void warnAboutSecondPaths(Resolved r, Set<String> include, Set<String> wantedPaths) {
        for (String second : r.takenBy.keySet()) {
            String first = r.takenBy.get(second);
            if (first == '') { continue; }
            Boolean all = r.emptyPaths.contains(second);
            for (String p : include) {
                if (!p.startsWith(second + '.')) { continue; }
                String rest = p.substring(second.length());
                if (wantedPaths.contains(first.toLowerCase() + rest)) { continue; }
                if (all) {
                    r.errors.add('"' + show(p) + '" would be left out: the records of "' + show(second) + '" are already copied through "' + show(first) +
                        '". Name the list under that path instead: "' + show(first + rest) + '".');
                } else {
                    r.warnings.add('"' + show(p) + '": ' + r.takenCount.get(second) + ' of the records of "' + show(second) + '" are copied through "' + show(first) +
                        '" instead, and this list is NOT copied for them. To copy it for them too, also name "' + show(first + rest) + '".');
                }
            }
        }
    }

    /**
     * A lookup that must be filled when a record is created, or cannot be changed afterwards, can only
     * point at a copy that already exists. So a level with such a lookup to another level is copied after
     * it, where that is possible. Parents always come before their children.
     */
    @TestVisible
    private static void orderByLinks(Resolved r) {
        Map<String, Set<Schema.SObjectType>> needs = new Map<String, Set<Schema.SObjectType>>();
        for (Node n : r.nodes) {
            if (n.depth == 0 || n.sourceIds.isEmpty()) { continue; }
            Set<Schema.SObjectType> types = new Set<Schema.SObjectType>();
            for (String f : fixedLookups(n)) { types.addAll(info(n.objectName).settable.get(f.toLowerCase()).getReferenceTo()); }
            if (!types.isEmpty()) { needs.put(n.path, types); }
        }
        if (needs.isEmpty()) { return; }
        List<Node> todo = new List<Node>(r.nodes);
        List<Node> done = new List<Node>{ todo.remove(0) };
        Set<String> donePaths = new Set<String>{ '' };
        while (!todo.isEmpty()) {
            // When levels wait for each other, the order found stays: the first one left goes next.
            Integer pick = 0;
            for (Integer i = 0; i < todo.size(); i++) {
                Node n = todo[i];
                if (!donePaths.contains(n.path.contains('.') ? n.path.substringBeforeLast('.') : '')) { continue; }
                Boolean waits = false;
                if (needs.containsKey(n.path)) {
                    for (Node other : todo) {
                        if (other.path != n.path && !other.sourceIds.isEmpty() && needs.get(n.path).contains(info(other.objectName).token)) { waits = true; break; }
                    }
                }
                if (!waits) { pick = i; break; }
            }
            Node next = todo.remove(pick);
            done.add(next);
            donePaths.add(next.path);
        }
        r.nodes = done;
    }

    /** The lookups of a level, apart from its parent, that the engine cannot set once the copy exists. */
    private static List<String> fixedLookups(Node n) {
        ObjInfo i = info(n.objectName);
        List<String> out = new List<String>();
        for (String f : i.copyFields) {
            Schema.DescribeFieldResult fd = i.settable.get(f.toLowerCase());
            if (fd.getType() == Schema.DisplayType.REFERENCE && f != n.parentField && !(fd.isNillable() && fd.isUpdateable())) { out.add(f); }
        }
        return out;
    }

    private static Boolean hasRelationship(ObjInfo i, String name) {
        for (Schema.ChildRelationship cr : i.d.getChildRelationships()) {
            if (cr.getRelationshipName() != null && cr.getRelationshipName().equalsIgnoreCase(name)) { return true; }
        }
        return false;
    }

    /** Leaving out an empty list (AccountContactRoles) while its lookalike is copied is usually a mix-up: say so. */
    private static void warnAboutLookalikes(Resolved r) {
        for (String p : parseList(r.request.excludeChildren)) {
            for (Node n : r.nodes) {
                if (n.depth == 0 || !n.byDefault || n.sourceIds.isEmpty()) { continue; }
                String left = ending(p).reverse();
                String copied = ending(n.path).reverse();
                Integer same = 0;
                while (same < left.length() && same < copied.length() && left.charAt(same) == copied.charAt(same)) { same++; }
                if (same >= 8 && left != copied) {
                    r.warnings.add('"' + show(p) + '" is left out, but "' + show(n.path) + '" (' + n.sourceIds.size() + ') is still copied. If the user wants those left out as well, name that path in excludeChildren.');
                }
            }
        }
    }

    /**
     * Salesforce makes the task of an email by itself, also for a copied email. Copying the source's task as
     * well would double it, so the tasks of the plan's emails leave the plan, with whatever hangs under them.
     * Done once the whole tree is known: a task can be found on one path before its email is on another.
     *
     * @return true when it took a query, which a run of the plan takes again
     */
    private static Boolean dropTasksOfEmails(Resolved r) {
        List<Id> emails = new List<Id>();
        Boolean tasks = false;
        for (Node n : r.nodes) {
            if (n.objectName == 'EmailMessage') { emails.addAll(n.sourceIds); }
            if (n.objectName == 'Task' && n.depth > 0 && !n.sourceIds.isEmpty()) { tasks = true; }
        }
        if (emails.isEmpty() || !tasks) { return false; }
        Set<Id> gone = new Set<Id>();
        for (EmailMessage m : [SELECT ActivityId FROM EmailMessage WHERE Id IN :emails AND ActivityId != null WITH USER_MODE]) {
            if (m.ActivityId != r.sourceId) { gone.add(m.ActivityId); }
        }
        // A parent comes before its children in the plan, so one pass also finds what hangs under such a task.
        for (Node n : r.nodes) {
            List<Id> kept = new List<Id>();
            for (Id i : n.sourceIds) {
                if (gone.contains(i) || gone.contains(r.parentOf.get(i))) { gone.add(i); } else { kept.add(i); }
            }
            Integer left = n.sourceIds.size() - kept.size();
            if (left == 0) { continue; }
            r.emailTasks.put(n.path.toLowerCase(), left);
            r.total -= left;
            n.sourceIds = kept;
        }
        r.allSourceIds.removeAll(gone);
        for (Id i : gone) { r.parentOf.remove(i); }
        List<String> stamps = new List<String>();
        for (String s : r.stamps) {
            if (!gone.contains((Id) s.substringBefore('@'))) { stamps.add(s); }
        }
        r.stamps = stamps;
        return true;
    }

    /** An included path that was never reached: wrong name, too deep, parent left out, or simply empty. */
    private static void explainUnused(Resolved r, String inputName, String path, Set<String> knownPaths,
                                      Set<String> wantedPaths, Integer maxDepth) {
        if (objectAt(info(r.rootObject).token, path) == null) {
            r.errors.add(unknownPath(inputName, path, knownPaths));
            return;
        }
        // The walk ended early: the path may lie in the part nobody looked at, and the plan says where it stops.
        if (r.stoppedBy != null) { return; }
        List<String> parts = path.split('\\.');
        if (parts.size() > maxDepth) {
            r.errors.add('"' + show(path) + '" is ' + parts.size() + ' levels below the record. One clone copies at most ' + maxDepth + ' levels.');
            return;
        }
        String above = '';
        for (Integer i = 0; i < parts.size() - 1; i++) {
            above += (above == '' ? '' : '.') + parts[i];
            if (r.blockedPaths.containsKey(above)) {
                r.warnings.add('"' + show(path) + '" is left out, because an admin rule never copies "' + show(above) + '".');
                return;
            }
            if (r.takenBy.containsKey(above)) { return; }
            if (r.emptyPaths.contains(above)) {
                r.warnings.add('"' + show(path) + '" has nothing to copy, because "' + show(above) + '" has no records here.');
                return;
            }
            if (!wantedPaths.contains(above)) {
                r.errors.add(inputName + ' names "' + show(path) + '", but its parent path "' + show(above) +
                    '" is not being copied. Add "' + show(above) + '" to includeChildren as well.');
                return;
            }
        }
    }

    /** True when records of this object are deleted together with the record this field points at. */
    private static Boolean isDetailOf(Schema.DescribeFieldResult fd, Schema.SObjectType child) {
        if (fd.getReferenceTo().size() != 1) { return false; }
        for (Schema.ChildRelationship cr : fd.getReferenceTo()[0].getDescribe().getChildRelationships()) {
            if (cr.getChildSObject() == child && cr.isCascadeDelete() && cr.getField() == fd.getSobjectField()) { return true; }
        }
        return false;
    }

    /** The object a chain of child relationship names leads to. Null when there is no such chain. */
    private static Schema.SObjectType objectAt(Schema.SObjectType root, String path) {
        Schema.SObjectType current = root;
        for (String part : path.split('\\.')) {
            Schema.SObjectType next;
            for (Schema.ChildRelationship cr : current.getDescribe().getChildRelationships()) {
                if (cr.getRelationshipName() != null && cr.getRelationshipName().equalsIgnoreCase(part)) {
                    next = cr.getChildSObject();
                    break;
                }
            }
            if (next == null) { return null; }
            current = next;
        }
        return current;
    }

    /**
     * A junction child also belongs to a second parent. When that parent is not in the tree, the
     * copy is attached to the EXISTING record, which then shows one more related record.
     * When that parent is in the tree but copied later, and the link cannot be set afterwards, the copy
     * stays on the ORIGINAL record. The plan says both.
     */
    private static void warnAboutOutsideParents(Resolved r) {
        Set<Schema.SObjectType> inTree = new Set<Schema.SObjectType>();
        for (Node n : r.nodes) { if (!n.sourceIds.isEmpty()) { inTree.add(info(n.objectName).token); } }
        Set<Id> earlier = new Set<Id>();
        List<String> unchecked = new List<String>();
        for (Node n : r.nodes) {
            if (n.depth > 0 && !n.sourceIds.isEmpty() && !warnAboutLinks(r, n, inTree, earlier)) { unchecked.add(show(n.path)); }
            earlier.addAll(n.sourceIds);
        }
        if (!unchecked.isEmpty()) {
            r.warnings.add('Whether the copies also show up on existing records, or keep pointing at original records, could not be checked for ' +
                String.join(unchecked, ', ') + ': this plan is too wide for that.');
        }
    }

    /** False when it could not be checked. */
    private static Boolean warnAboutLinks(Resolved r, Node n, Set<Schema.SObjectType> inTree, Set<Id> earlier) {
        if (n.objectName == 'ContentDocumentLink') {
            r.alsoLinked.add(show(n.path) + ': the copies show the SAME files, not copies of them. A new version of a file appears on both records.');
            return true;
        }
        ObjInfo i = info(n.objectName);
        Set<String> details = new Set<String>();
        List<String> fields = new List<String>();
        for (String f : fixedLookups(n)) {
            Schema.DescribeFieldResult fd = i.settable.get(f.toLowerCase());
            Boolean isDetail = !fd.isNillable() && isDetailOf(fd, i.token);
            Boolean intoTree = false;
            for (Schema.SObjectType t : fd.getReferenceTo()) { if (inTree.contains(t)) { intoTree = true; } }
            if (isDetail) { details.add(f); }
            if (isDetail || intoTree) { fields.add(f); }
        }
        if (fields.isEmpty()) { return true; }
        if (Limits.getQueries() >= CHECK_BUDGET) { return false; }
        Map<String, Integer> outside = new Map<String, Integer>();
        Map<String, Integer> original = new Map<String, Integer>();
        try {
            for (SObject row : Database.queryWithBinds(
                    'SELECT ' + String.join(fields, ', ') + ' FROM ' + n.objectName + ' WHERE Id IN :ids',
                    new Map<String, Object>{ 'ids' => n.sourceIds }, AccessLevel.USER_MODE)) {
                for (String f : fields) {
                    Id ref = (Id) row.get(f);
                    if (ref == null) { continue; }
                    if (!r.allSourceIds.contains(ref)) {
                        if (!details.contains(f)) { continue; }
                        String o = ref.getSObjectType().getDescribe().getName();
                        outside.put(o, (outside.containsKey(o) ? outside.get(o) : 0) + 1);
                    } else if (!earlier.contains(ref)) {
                        original.put(f, (original.containsKey(f) ? original.get(f) : 0) + 1);
                    }
                }
            }
        } catch (Exception e) {
            return false;
        }
        for (String o : outside.keySet()) {
            r.alsoLinked.add(show(n.path) + ': ' + (outside.get(o) * r.copies) + ' of the new records will also show up on existing ' + o + ' records.');
        }
        for (String f : original.keySet()) {
            r.warnings.add(show(n.path) + ': up to ' + (original.get(f) * r.copies) + ' of the new records will keep pointing at the ORIGINAL record in ' + n.objectName + ' > ' + f +
                ', not at its copy. That field has to be filled when a record is created, and the record it points at is copied later. ' +
                'Leave the list out, or give the field a value with setFields, if that is not wanted.');
        }
        return true;
    }

    /**
     * An order's contract must belong to the order's account. When the account is copied and the contract
     * is not, the engine leaves the link out (losesContract), and the plan says so.
     */
    private static void warnAboutContracts(Resolved r) {
        for (Node n : r.nodes) {
            if (n.objectName != 'Order' || n.sourceIds.isEmpty() || !info('Order').settable.containsKey('contractid') ||
                !room(r, 'whether copied orders lose their contract')) { continue; }
            Integer count = 0;
            for (SObject row : Database.queryWithBinds('SELECT AccountId, ContractId FROM Order WHERE Id IN :ids AND ContractId != null',
                    new Map<String, Object>{ 'ids' => n.sourceIds }, AccessLevel.USER_MODE)) {
                if (losesContract(r, row)) { count++; }
            }
            if (count > 0) {
                r.warnings.add(show(n.path) + ': ' + count + ' source order(s) belong to a contract that is not copied. Their copies have no contract, because a contract of another account cannot be used.');
            }
        }
    }

    /** A copied deal that is already won counts as revenue again. */
    private static void warnAboutWonDeals(Resolved r) {
        for (Node n : r.nodes) {
            if (n.objectName != 'Opportunity' || n.sourceIds.isEmpty() || (n.depth == 0 && r.targetParentId != null)) { continue; }
            Map<String, String> sets = r.setByObject.get('opportunity');
            Map<String, String> rootSets = n.depth == 0 ? r.setByObject.get(ROOT) : null;
            if ((sets != null && sets.containsKey('stagename')) || (rootSets != null && rootSets.containsKey('stagename'))) { continue; }
            if (!room(r, 'whether copied opportunities are already won')) { continue; }
            Integer won = [SELECT COUNT() FROM Opportunity WHERE Id IN :n.sourceIds AND IsWon = true WITH USER_MODE];
            if (won > 0) {
                r.warnings.add((n.depth == 0 ? 'This opportunity' : show(n.path) + ': ' + won + ' of them') + (won == 1 ? ' is' : ' are') +
                    ' already won. The copy counts as won revenue a second time in reports and forecasts. Set Opportunity > StageName to an open stage, or leave won deals out, unless that is wanted.');
            }
        }
    }

    /** The engine saves past duplicate rules that only alert, so the plan has to mention them. */
    private static void warnAboutDuplicates(Resolved r) {
        Set<String> names = new Set<String>();
        for (Node n : r.nodes) {
            if (!n.sourceIds.isEmpty() && !(n.depth == 0 && r.targetParentId != null)) { names.add(n.objectName); }
        }
        if (names.isEmpty() || !room(r, 'whether duplicate rules cover the copies')) { return; }
        Set<String> ruled = new Set<String>();
        for (DuplicateRule d : [SELECT SobjectType FROM DuplicateRule WHERE IsActive = true AND SobjectType IN :names WITH SYSTEM_MODE]) {
            ruled.add(d.SobjectType);
        }
        if (!ruled.isEmpty()) {
            r.warnings.add('This org has duplicate rules for ' + String.join(new List<String>(ruled), ', ') +
                '. The copies can show up as duplicates, and a rule that blocks stops the clone.');
        }
    }

    private static void addUnseen(Resolved r, Node parent, Schema.ChildRelationship cr) {
        if (!r.unseen.containsKey(parent.path)) { r.unseen.put(parent.path, new List<Schema.ChildRelationship>()); }
        r.unseen.get(parent.path).add(cr);
    }

    /**
     * The clone runs with the user's own access. Records the user cannot see, and lists the user may not
     * copy, would be missing without a word.
     */
    private static void warnAboutUnseen(Resolved r) {
        Unseen look = new Unseen();
        List<String> unchecked = new List<String>();
        for (Node n : r.nodes) {
            if (n.depth > 0) {
                // Two counts for each list of the plan.
                Boolean more = Limits.getQueries() >= CHECK_BUDGET - 1 ? null : look.hasMore(n, parentIds(r, n));
                if (more == null) { unchecked.add(show(n.path)); } else if (more) { addOnce(r.hidden, show(n.path)); }
            }
            if (!r.unseen.containsKey(n.path)) { continue; }
            Set<String> unknown = new Set<String>();
            for (String rel : look.withRecords(n, r.unseen.get(n.path), unknown)) { addOnce(r.hidden, show(n.path == '' ? rel : n.path + '.' + rel)); }
            for (String rel : unknown) { unchecked.add(show(n.path == '' ? rel : n.path + '.' + rel)); }
        }
        r.unseenUnchecked = unchecked.size();
        if (!r.hidden.isEmpty()) {
            r.warnings.add('You do not have access to some records under ' + String.join(r.hidden, ', ') +
                '. They are NOT copied. For a complete copy, someone with access to all of them has to run the clone.');
        }
        if (!unchecked.isEmpty()) {
            // A wide plan leaves no room for this check. A few lists are named, the rest counted.
            Integer more = unchecked.size() - 5;
            while (unchecked.size() > 5) { unchecked.remove(5); }
            r.warnings.add('Whether you can see every record could not be checked for ' + String.join(unchecked, ', ') +
                (more > 0 ? ' and ' + more + ' more lists' : '') +
                (Limits.getQueries() >= CHECK_BUDGET - 1 ? ' (the plan is too wide to check them all)' : '') +
                '. Records you cannot see are NOT copied.');
        }
    }

    private static List<Id> parentIds(Resolved r, Node child) {
        String above = child.path.contains('.') ? child.path.substringBeforeLast('.') : '';
        for (Node n : r.nodes) { if (n.path == above) { return n.sourceIds; } }
        return new List<Id>();
    }

    /**
     * Only answers "are there records this user cannot see", never which or how many. Conditions the
     * user typed are not used here, because they could be used to guess hidden values.
     */
    private without sharing class Unseen {
        public List<SObject> rows(String q, Map<String, Object> binds) {
            return Database.queryWithBinds(q, binds, AccessLevel.SYSTEM_MODE);
        }

        /**
         * Counts, and reads no rows: a wide plan must not use up the rows of the request on this check.
         * Null when it could not be checked.
         */
        public Boolean hasMore(Node n, List<Id> parents) {
            String quirk = quirkFilter(n.objectName, info(n.objectName));
            String q = 'SELECT COUNT() FROM ' + n.objectName + ' WHERE ' + n.parentField + ' IN :parents' + (quirk == null ? '' : ' AND ' + quirk);
            Map<String, Object> binds = new Map<String, Object>{ 'parents' => parents };
            try {
                Integer everyone = Database.countQueryWithBinds(q, binds, AccessLevel.SYSTEM_MODE);
                // Rows left out for another reason (a filter, a second path, the task of a copied email) are not hidden.
                return everyone > n.sourceIds.size() && everyone > Database.countQueryWithBinds(q, binds, AccessLevel.USER_MODE);
            } catch (Exception e) {
                return null;
            }
        }

        /** @param unknown filled with the lists that could not be checked */
        public Set<String> withRecords(Node parent, List<Schema.ChildRelationship> rels, Set<String> unknown) {
            List<Look> looks = new List<Look>();
            for (Schema.ChildRelationship cr : rels) { looks.add(new Look(cr, false)); }
            Lists lists = new Lists();
            lists.asSystem = true;
            lists.budget = CHECK_BUDGET;
            readLists(parent, looks, lists);
            unknown.addAll(lists.unknown);
            return lists.counts.keySet();
        }
    }

    /** True when nothing is closed to this user: every record can be seen, and every object that can be created at all. */
    private static Boolean modifiesAllData() {
        return [SELECT COUNT() FROM PermissionSetAssignment
                WHERE AssigneeId = :UserInfo.getUserId() AND IsActive = true AND PermissionSet.PermissionsModifyAllData = true
                WITH SYSTEM_MODE] > 0;
    }

    /**
     * Looking at the lists of every object in a wide tree takes CPU time, about a sixth of a second for each
     * object. That limit cannot be caught either, so the walk ends at seven tenths of it.
     */
    private static Boolean cpuSpent() {
        return Limits.getCpuTime() > Limits.getLimitCpuTime() * 7 / 10;
    }

    /**
     * True while this request has queries left for a check that is not the plan itself. Otherwise the plan
     * says which check it had no room for.
     */
    private static Boolean room(Resolved r, String check) {
        if (Limits.getQueries() < CHECK_BUDGET) { return true; }
        addOnce(r.notChecked, check);
        return false;
    }

    public static Boolean losesContract(Resolved r, SObject order) {
        return r.allSourceIds.contains((Id) order.get('AccountId')) && !r.allSourceIds.contains((Id) order.get('ContractId'));
    }

    /** The signs of a condition. The name of a list has none of them. */
    private static final Pattern CONDITION_SIGNS = Pattern.compile('[\\[\\]=<>!\'"]');

    /**
     * Lists are named, and a condition goes in childFilters. A name that carries a condition is taken out
     * and refused: left in, it would name nothing, and the plan would be made as if nobody had asked.
     */
    private static void refuseConditions(Resolved r, String inputName, Set<String> names) {
        List<String> found = new List<String>();
        for (String p : new List<String>(names)) {
            if (!CONDITION_SIGNS.matcher(p).find()) { continue; }
            names.remove(p);
            found.add(p);
        }
        if (found.isEmpty()) { return; }
        // Said in whole sentences, without a pattern to fill in: a model fills a pattern with the condition
        // it was given, and for a list that was to be left out that is the wrong way round.
        r.errors.add(inputName + ' takes the names of related lists, and this carries a condition: ' + String.join(found, ', ') + '. ' +
            (inputName == 'excludeChildren' ?
                'To leave out only some records of a list, take the list out of excludeChildren and give childFilters the condition ' +
                'of the records that ARE copied: the opposite of what is to be left out.' :
                'Name the list without the condition, and give the condition to childFilters: it says which records of the list are copied.'));
    }

    private static String unknownPath(String inputName, String path, Set<String> knownPaths) {
        List<String> near = new List<String>();
        String last = path.substringAfterLast('.');
        if (String.isBlank(last)) { last = path; }
        last = last.removeEnd('__r').removeEnd('s');
        for (String k : knownPaths) {
            if (k.toLowerCase().contains(last)) { near.add(k); }
            if (near.size() == 12) { break; }
        }
        return inputName + ' names "' + show(path) + '", which is not a child relationship path of the records being copied' +
            (near.isEmpty() ? '. Use the exact paths the preview lists.' : '. Did you mean: ' + show(String.join(near, ', ')) + '?');
    }

    // ---------------------------------------------------------------------------------------
    // Reading a level: 20 lists in one query
    // ---------------------------------------------------------------------------------------

    /** One related list in such a query: its records are read to be copied, or it is only asked whether it holds any. */
    private class Look {
        public Schema.ChildRelationship cr;
        public String rel;
        public Boolean read;
        /** An admin rule never copies this list. */
        public Boolean blocked = false;

        public Look(Schema.ChildRelationship cr, Boolean read) {
            this.cr = cr;
            this.rel = cr.getRelationshipName();
            this.read = read;
        }

        /** @param most how many records of the list one parent returns */
        public String subquery(Integer most) {
            Schema.SObjectType child = cr.getChildSObject();
            String name = child.getDescribe().getName();
            String quirk = quirkFilter(name, name == 'Contact' ? info(child) : null);
            return '(SELECT Id' + (read ? ', ' + cr.getField().getDescribe().getName() + (hasStamp(child) ? ', LastModifiedDate' : '') : '') +
                ' FROM ' + rel + (quirk == null ? '' : ' WHERE ' + quirk) + ' LIMIT ' + most + ')';
        }
    }

    /** How the lists of one level are asked, and what they answered. */
    private class Lists {
        /** Only the check for records this user cannot see reads as the system, see Unseen. */
        public Boolean asSystem = false;
        /** No query is made once the request has made this many. */
        public Integer budget = walkBudget;
        /** How far a list that is only looked at is counted. */
        public Integer countUpTo = 1;
        /** list -> its records, for a list that is read to be copied. No entry: none. */
        public Map<String, List<SObject>> rows = new Map<String, List<SObject>>();
        /** list -> how many records it holds, for a list that is only looked at. No entry: none. */
        public Map<String, Integer> counts = new Map<String, Integer>();
        /** lists to copy that are read on their own: with a condition, longer than this query returns, or not readable in it */
        public Set<String> alone = new Set<String>();
        /** of those, the lists this request had no subquery left for */
        public Set<String> spilled = new Set<String>();
        /** lists nothing is known about: no room was left to look, or the look failed */
        public Set<String> unknown = new Set<String>();
        /** the queries made. A run of the plan makes them again. */
        public Integer queries = 0;
    }

    /** Asks the lists of one level, 20 in a query: more subqueries than that Salesforce does not take. */
    private static void readLists(Node parent, List<Look> looks, Lists out) {
        // A level that lost its records (the tasks of copied emails) has nothing below it to ask about.
        if (parent.sourceIds.isEmpty()) { return; }
        for (Integer i = 0; i < looks.size(); i += 20) {
            List<Look> batch = new List<Look>();
            for (Integer j = i; j < looks.size() && j < i + 20; j++) { batch.add(looks[j]); }
            readBatch(parent, batch, out);
        }
    }

    /**
     * One query on the parents with a subquery for each list. A list that cannot be asked this way fails
     * the whole query, so on a failure the batch is halved until that list is alone.
     */
    private static void readBatch(Node parent, List<Look> batch, Lists out) {
        if (Limits.getQueries() >= out.budget || cpuSpent()) {
            for (Look l : batch) { out.unknown.add(l.rel); }
            return;
        }
        // Each subquery also counts against a second limit, 300 in one request. Past it, a list to copy can
        // still be read on its own.
        if (Limits.getAggregateQueries() + batch.size() > Limits.getLimitAggregateQueries() - 5) {
            for (Look l : batch) {
                if (l.read) { out.alone.add(l.rel); out.spilled.add(l.rel); } else { out.unknown.add(l.rel); }
            }
            return;
        }
        // Every parent and every record found is a row, and one request may read 50,000. So a parent returns
        // only so many records of a list, and a list that reaches that number is read on its own.
        Integer rowsLeft = Limits.getLimitQueryRows() - Limits.getQueryRows() - ROW_MARGIN;
        Integer most = Math.min(MOST_PER_PARENT, (rowsLeft / parent.sourceIds.size() - 1) / batch.size());
        if (most >= 1) {
            try {
                String q = 'SELECT Id';
                for (Look l : batch) { q += ', ' + l.subquery(l.read ? most : Math.min(most, out.countUpTo)); }
                q += ' FROM ' + parent.objectName + ' WHERE Id IN :ids';
                Map<String, Object> binds = new Map<String, Object>{ 'ids' => parent.sourceIds };
                Map<String, List<SObject>> found = new Map<String, List<SObject>>();
                Set<String> full = new Set<String>();
                // Only a query that runs inside Unseen passes over sharing.
                for (SObject row : out.asSystem ? new Unseen().rows(q, binds) : Database.queryWithBinds(q, binds, AccessLevel.USER_MODE)) {
                    for (Look l : batch) {
                        List<SObject> kids = row.getSObjects(l.rel);
                        if (kids == null || kids.isEmpty()) { continue; }
                        if (l.read && kids.size() >= most) { full.add(l.rel); }
                        if (!found.containsKey(l.rel)) { found.put(l.rel, new List<SObject>()); }
                        found.get(l.rel).addAll(kids);
                    }
                }
                for (Look l : batch) {
                    List<SObject> kids = found.get(l.rel);
                    if (kids != null && l.read) { out.rows.put(l.rel, kids); }
                    if (kids != null && !l.read) { out.counts.put(l.rel, kids.size()); }
                    // What was read of a longer list still tells that it holds records.
                    if (full.contains(l.rel)) { out.alone.add(l.rel); }
                }
                out.queries++;
                return;
            } catch (Exception e) {
                // Falls through to the halves.
            }
        }
        if (batch.size() == 1) {
            if (batch[0].read) { out.alone.add(batch[0].rel); } else { out.unknown.add(batch[0].rel); }
            return;
        }
        List<Look> first = new List<Look>();
        List<Look> second = new List<Look>();
        for (Integer i = 0; i < batch.size(); i++) {
            if (i < batch.size() / 2) { first.add(batch[i]); } else { second.add(batch[i]); }
        }
        readBatch(parent, first, out);
        readBatch(parent, second, out);
    }

    /**
     * A preview also says what the plan does not copy: which of the other lists hold records. It runs after
     * the walk, so it only takes what the plan itself did not need, and a list it could not ask is named.
     */
    private static void lookAtOthers(Resolved r, Map<String, List<Look>> others) {
        for (Node parent : r.nodes) {
            List<Look> looks = others.get(parent.path);
            if (looks == null) { continue; }
            Lists lists = new Lists();
            lists.countUpTo = parent.depth == 0 ? 101 : 1;
            readLists(parent, looks, lists);
            List<String> unknown = new List<String>();
            for (Look l : looks) {
                String path = parent.path == '' ? l.rel : parent.path + '.' + l.rel;
                String childName = l.cr.getChildSObject().getDescribe().getName();
                Integer found = lists.counts.get(l.rel);
                if (lists.unknown.contains(l.rel)) {
                    unknown.add(l.rel);
                } else if (found != null && l.blocked) {
                    r.blockedPaths.put(path.toLowerCase(), show(path) + ' (' + childName + '): never copied');
                } else if (found != null) {
                    // Below a list that is copied at all levels, a list is named once, not once for each level.
                    String listPath = canonical(path, r.deepPaths);
                    if (listPath == canonical(parent.path, r.deepPaths)) { listPath = path; }
                    addOnce(r.available, show(listPath) + ' (' + childName + '): ' +
                        (parent.depth > 0 ? 'has records' : (found > 100 ? 'more than 100 records' : some(found, 'record'))));
                }
            }
            // Nobody asked for these lists, so a level gets one line for them and not one for each.
            if (!unknown.isEmpty()) {
                r.unchecked.add((parent.path == '' ? 'Of the record itself' : 'Below ' + show(parent.path)) + ': ' + shortList(unknown));
            }
        }
    }

    /**
     * Everything was asked for and the walk ends inside a level. Of the lists of that level from this one on,
     * those that hold records the plan does not have yet are named as not copied. Where nobody could look,
     * the level itself is named: the plan did not look at everything below it.
     */
    private static void leaveRest(Resolved r, Node parent, List<Schema.ChildRelationship> toCopy, Integer first, Lists lists) {
        Boolean notLooked = false;
        for (Integer i = first; i < toCopy.size(); i++) {
            String rel = toCopy[i].getRelationshipName();
            Boolean holds = false;
            if (lists.rows.containsKey(rel)) {
                for (SObject row : lists.rows.get(rel)) {
                    if (!r.allSourceIds.contains(row.Id)) { holds = true; break; }
                }
            }
            if (holds) {
                r.notReached.add(show(parent.path == '' ? rel : parent.path + '.' + rel) + ' (' + toCopy[i].getChildSObject().getDescribe().getName() + ')');
            } else if (lists.alone.contains(rel) || lists.unknown.contains(rel)) {
                notLooked = true;
            }
        }
        if (notLooked) { r.notLookedBelow.add((parent.path == '' ? 'the record itself' : show(parent.path)) + ' (not all of it)'); }
    }

    /** True when records of this object can have related lists that a clone copies. */
    private static Boolean hasLists(String objectName) {
        for (Schema.ChildRelationship cr : info(objectName).d.getChildRelationships()) {
            if (cr.getRelationshipName() != null && !cr.isDeprecatedAndHidden() &&
                !isNever(cr.getChildSObject().getDescribe().getName()) && isCopyable(cr)) { return true; }
        }
        return false;
    }

    // ---------------------------------------------------------------------------------------
    // Field rules: clearFields and setFields
    // ---------------------------------------------------------------------------------------

    /** A part of a background clone starts from the saved list of records, not from a new search. */
    public static Resolved restore(Request req, List<Node> nodes) {
        Resolved r = new Resolved();
        r.request = req;
        r.sourceId = findId(req.sourceRecord);
        r.targetParentId = findId(req.targetParent);
        r.rootObject = info(r.sourceId.getSObjectType()).name;
        r.copies = (req.copies == null || req.copies < 1) ? 1 : req.copies;
        r.nodes = nodes;
        for (Node n : nodes) {
            info(Schema.describeSObjects(new List<String>{ n.objectName })[0].getSObjectType());
            r.allSourceIds.addAll(n.sourceIds);
            if (n.depth > 0 || r.targetParentId == null) { r.total += n.sourceIds.size(); }
        }
        resolveFieldRules(r);
        return r;
    }

    private static void resolveFieldRules(Resolved r) {
        Set<String> objectsInTree = new Set<String>();
        for (Node n : r.nodes) {
            if (n.depth == 0 && r.targetParentId != null) { continue; }
            objectsInTree.add(n.objectName.toLowerCase());
        }

        resolveNeverFields(r, objectsInTree);

        // What the request says about a field wins over what a template says about the same field of the
        // same records, however each was written (Name, Account.Name, Contacts.Description). The two can
        // only be compared here, where every name has been worked out. So the request's rules come first,
        // and a rule of the template is left out where the request has spoken.
        Set<String> templateRules = r.request.templateRules == null ? new Set<String>() : r.request.templateRules;
        Set<String> spoken = new Set<String>();
        // Rules of the template that the request has replaced altogether.
        Set<String> deadClears = new Set<String>();
        Set<String> deadSets = new Set<String>();
        // The fields of the top record that a rule of the template about that record leaves empty, or would.
        Set<String> emptiedOnTop = new Set<String>();
        Map<String, String> sets = parsePairs(r.request.setFields, 'setFields', r.errors);
        if (sets.containsKey(ALL_DATES)) {
            try {
                r.dateShift = new DateShift(unquote(sets.get(ALL_DATES)).toLowerCase());
            } catch (Exception e) {
                r.errors.add('setFields: allDates needs one signed whole number and a unit, such as +1y, -2m or +14d.');
            }
        }
        for (Boolean ofTemplate : new List<Boolean>{ false, true }) {
            for (String item : parseList(r.request.clearFields)) {
                if (templateRules.contains(item) != ofTemplate) { continue; }
                String obj = item.contains('.') ? objectKey(r, objectsInTree, item.substringBeforeLast('.')) : ROOT;
                String fld = item.contains('.') ? item.substringAfterLast('.') : item;
                if (isIdleTemplateRule(r, objectsInTree, item, obj)) { continue; }
                // A whole address or name: clear its parts.
                ObjInfo i = obj == ROOT || objectsInTree.contains(obj) ? info(obj == ROOT ? r.rootObject : obj) : null;
                Set<String> parts = i == null || i.settable.containsKey(fld) ? new Set<String>() : withLinked(i, fld);
                if (!parts.isEmpty() && !(obj == ROOT && r.targetParentId != null)) {
                    Set<String> whole = parts;
                    parts = claim(r, obj, whole, spoken, ofTemplate);
                    if (parts.isEmpty()) {
                        deadClears.add(item);
                    } else if (ofTemplate && obj == ROOT) {
                        emptiedOnTop.addAll(whole);
                    }
                    r.clearByObject.get(obj).addAll(parts);
                    for (String part : parts) {
                        if (isRequired(i.name.toLowerCase(), i.settable.get(part))) {
                            r.errors.add('clearFields: ' + ruleName(r, obj, i.settable.get(part)) + ' is required, so it cannot be left out. Give it a value with setFields.');
                        }
                    }
                    continue;
                }
                if (claim(r, obj, new Set<String>{ fld }, spoken, ofTemplate).isEmpty()) {
                    deadClears.add(item);
                    continue;
                }
                Schema.DescribeFieldResult fd = fieldFor(r, objectsInTree, 'clearFields', obj, fld);
                if (fd == null) { continue; }
                if (isRequired(obj == ROOT ? r.rootObject.toLowerCase() : obj, fd)) {
                    r.errors.add('clearFields: ' + ruleName(r, obj, fd) + ' is required, so it cannot be left out. Give it a value with setFields.');
                    continue;
                }
                Set<String> linked = withLinked(info(obj == ROOT ? r.rootObject : obj), fld);
                if (ofTemplate && obj == ROOT) { emptiedOnTop.addAll(linked); }
                r.clearByObject.get(obj).addAll(claim(r, obj, linked, spoken, ofTemplate));
            }

            for (String item : sets.keySet()) {
                if (item == ALL_DATES) { continue; }
                if (templateRules.contains(item) != ofTemplate) { continue; }
                String obj = item.contains('.') ? objectKey(r, objectsInTree, item.substringBeforeLast('.')) : ROOT;
                String fld = item.contains('.') ? item.substringAfterLast('.') : item;
                if (isIdleTemplateRule(r, objectsInTree, item, obj)) { continue; }
                if (claim(r, obj, new Set<String>{ fld }, spoken, ofTemplate).isEmpty()) {
                    deadSets.add(item);
                    continue;
                }
                Schema.DescribeFieldResult fd = fieldFor(r, objectsInTree, 'setFields', obj, fld);
                if (fd == null) { continue; }
                String raw = sets.get(item);
                String objName = obj == ROOT ? r.rootObject.toLowerCase() : obj;
                Set<String> never = r.neverByObject.get(objName);
                String problem = never != null && never.contains(fld) && usesSource(fd, raw)
                    ? 'an admin rule never copies the source value of this field. Give it a new value instead'
                    : placeholderProblem(info(objName), raw);
                if (problem == null) { problem = valueProblem(fd, raw); }
                if (problem != null) {
                    r.errors.add('setFields: "' + raw.abbreviate(80) + '" cannot be used for ' + ruleName(r, obj, fd) + ' (' + fd.getType() + '): ' + problem);
                    continue;
                }
                r.setByObject.get(obj).put(fld, raw);
            }
        }
        // A template can leave a whole address of the top record empty, and the request can give every record
        // of that object a city. Here the request wins, so the top record gets the city. In a template made
        // from this plan both would be rules of the template, and there a rule about the record itself wins
        // over a rule about its object: the city would be lost. So the plan also says the request's value
        // about the record itself. That changes nothing here, and the template does what this plan does.
        Map<String, String> ofObject = r.setByObject.get(r.rootObject.toLowerCase());
        Map<String, String> alsoOnTop = new Map<String, String>();
        for (String f : emptiedOnTop) {
            if (ofObject != null && ofObject.containsKey(f) && !r.clearByObject.get(ROOT).contains(f) && !r.setByObject.get(ROOT).containsKey(f)) {
                alsoOnTop.put(f, ofObject.get(f));
            }
        }
        // A rule that the request has replaced leaves the plan, so that the plan holds what it does and no
        // more. Saved as a new template, it would otherwise bring the replaced value back: in a template
        // nothing says any more which of two rules for one field came first.
        if (!deadClears.isEmpty() || !deadSets.isEmpty() || !alsoOnTop.isEmpty()) {
            Set<String> clears = parseList(r.request.clearFields);
            clears.removeAll(deadClears);
            for (String item : deadSets) { sets.remove(item); }
            sets.putAll(alsoOnTop);
            r.request.clearFields = String.join(new List<String>(clears), ', ');
            r.request.setFields = joinPairs(sets);
            templateRules.removeAll(deadClears);
            templateRules.removeAll(deadSets);
        }
        requireNeverFields(r);
        if (r.dateShift != null && r.errors.isEmpty()) { resolveDates(r); }
    }

    /** Apply the offset to each source value independently, including across leap years. */
    public class DateShift {
        public Integer amount;
        public String unit;

        public DateShift(String value) {
            if (!OFFSET.matcher(value).matches()) { throw new PlanException('Invalid date offset'); }
            amount = Integer.valueOf(value.left(value.length() - 1).removeStart('+'));
            unit = value.right(1);
            // Reject an offset that cannot even be represented, before saving a draft.
            move(Date.today());
        }

        public Object move(Object source) {
            if (source == null) { return null; }
            if (source instanceof Date) {
                Date day = (Date) source;
                return unit == 'y' ? day.addYears(amount) : unit == 'm' ? day.addMonths(amount) : day.addDays(amount);
            }
            Datetime instant = (Datetime) source;
            return unit == 'y' ? instant.addYears(amount) : unit == 'm' ? instant.addMonths(amount) : instant.addDays(amount);
        }

        public String label() {
            return (amount >= 0 ? '+' : '-') + some(Math.abs(amount), unit == 'y' ? 'year' : unit == 'm' ? 'month' : 'day');
        }
    }

    /** Derive the scope from the actual copy rules, once per type and separately for the top record. */
    private static void resolveDates(Resolved r) {
        List<String> signature = new List<String>();
        for (Node n : r.nodes) {
            if (n.sourceIds.isEmpty() || (n.depth == 0 && r.targetParentId != null)) { continue; }
            String scope = n.depth == 0 ? ROOT : n.objectName.toLowerCase();
            if (r.shiftFields.containsKey(scope)) { continue; }
            ObjInfo i = info(n.objectName);
            Set<String> names = DeepCloneEngine.shiftableDates(r, n, i);
            r.shiftFields.put(scope, names);
            for (String name : names) { signature.add(scope + '.' + name); }
        }
        signature.sort();
        String actual = EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(String.join(signature, ','))));
        if (r.request.dateFieldSignature != null && r.request.dateFieldSignature != actual) {
            r.errors.add('The date fields available for this copy have changed. Preview again before copying.');
        }
        r.request.dateFieldSignature = actual;
    }

    /** Prefer the required representation of linked dates (e.g. the start and duration of an event). */
    public static Set<String> dateAliases(ObjInfo i, String field) {
        String key = i.name.toLowerCase();
        return NEEDED.contains(key + '.' + field) ? replacedBy(i, field) : new Set<String>();
    }

    /**
     * The fields a rule may change. A rule of the request gets them all and is remembered: for its object,
     * and for the record itself when that is a record of this object. A rule of a template gets the fields
     * the request has not spoken about.
     */
    private static Set<String> claim(Resolved r, String obj, Set<String> fields, Set<String> spoken, Boolean ofTemplate) {
        if (!r.clearByObject.containsKey(obj)) { r.clearByObject.put(obj, new Set<String>()); }
        if (!r.setByObject.containsKey(obj)) { r.setByObject.put(obj, new Map<String, String>()); }
        Boolean alsoRoot = obj == r.rootObject.toLowerCase() && r.targetParentId == null;
        Set<String> out = new Set<String>();
        for (String f : fields) {
            if (ofTemplate && spoken.contains(obj + '.' + f)) { continue; }
            out.add(f);
            if (ofTemplate) { continue; }
            spoken.add(obj + '.' + f);
            if (alsoRoot) { spoken.add(ROOT + '.' + f); }
        }
        return out;
    }

    /**
     * A template is written once and used on many records. A field rule of it that has nothing to work on
     * in this clone (no such records here) is left out with a line. From the request itself that is an error.
     */
    private static Boolean isIdleTemplateRule(Resolved r, Set<String> objectsInTree, String item, String obj) {
        if (r.request.templateRules == null || !r.request.templateRules.contains(item)) { return false; }
        if (obj == ROOT ? r.targetParentId == null : objectsInTree.contains(obj)) { return false; }
        r.warnings.add('The template\'s rule for "' + show(item) + '" has nothing to change in this clone and is left out.');
        return true;
    }

    /** The object a field rule is about. The name of its related list (Events) works as well. */
    private static String objectKey(Resolved r, Set<String> objectsInTree, String name) {
        if (objectsInTree.contains(name)) { return name; }
        for (Node n : r.nodes) {
            if (n.depth > 0 && ('.' + n.path.toLowerCase()).endsWith('.' + name)) { return n.objectName.toLowerCase(); }
        }
        return name;
    }

    /** Where an admin finds the settings, as the messages name it. */
    public static final String SETTINGS_PLACE = 'Setup, under Custom Settings, Deep Clone Settings';

    /** Tests set their own settings, so an org's real settings do not change the result. */
    @TestVisible private static Deep_Clone_Settings__c settingsForTest;

    /**
     * Reads the limits of a clone from the Deep Clone Settings (hierarchy custom setting): how many
     * levels down one clone looks, how many records and related lists it may copy, and from how many
     * records it runs in the background. There is no list of objects: a user can clone what they can read
     * and create, unless a Clone Rule names the object. The organization's values, or those an
     * admin gave the user's profile or the user. A field left empty there falls back to the level above.
     * No defaults here: where a value is not set, nothing may be cloned, and the plan says where to set it.
     * The record limit cannot go above what the background copy can do.
     */
    public static void loadSettings(Request p) {
        Deep_Clone_Settings__c s = settingsForTest != null ? settingsForTest : Deep_Clone_Settings__c.getInstance();
        if (s == null) { s = new Deep_Clone_Settings__c(); }
        p.maxDepth = s.Max_Levels__c?.intValue();
        p.maxRecords = s.Max_Records__c == null ? null : Math.min(s.Max_Records__c.intValue(), DeepCloneBackground.MAX_RECORDS);
        p.maxLists = s.Max_Lists__c?.intValue();
        p.backgroundAbove = s.Background_Above__c?.intValue();
    }

    /** The settings a plan was made under, as one text: the run compares it with the settings of now. */
    public static String settingsKey(Request p) {
        return p.maxDepth + '|' + p.maxRecords + '|' + p.maxLists + '|' + p.backgroundAbove;
    }

    /** Tests set their own rules, so an org's real rules do not change the result. */
    @TestVisible private static List<Clone_Rule__mdt> rulesForTest;

    /**
     * Reads the active Clone Rule records (custom metadata). An object alone is never copied, a field alone
     * is blocked on every object. System mode: the rules must also hold for a user who cannot see them.
     */
    public static void loadRules(Request p) {
        List<String> objects = new List<String>();
        List<String> fields = new List<String>();
        List<Clone_Rule__mdt> rules = [SELECT Object__c, Field__c FROM Clone_Rule__mdt WHERE Active__c = true
                                       WITH SYSTEM_MODE ORDER BY DeveloperName];
        if (rulesForTest != null) { rules = rulesForTest; }
        for (Clone_Rule__mdt rule : rules) {
            if (String.isBlank(rule.Field__c)) {
                objects.add(rule.Object__c);
            } else {
                fields.add(String.isBlank(rule.Object__c) || rule.Field__c.contains('.') ? rule.Field__c : rule.Object__c + '.' + rule.Field__c);
            }
        }
        p.neverCopyObjects = String.join(objects, ',');
        p.neverCopyFields = String.join(fields, ',');
    }

    /** neverCopyFields: Object.Field for one object, a field name alone for every object. */
    private static void resolveNeverFields(Resolved r, Set<String> objectsInTree) {
        for (String item : parseList(r.request.neverCopyFields)) {
            String obj = item.contains('.') ? item.substringBefore('.') : null;
            String fld = item.contains('.') ? item.substringAfter('.') : item;
            if (obj != null && !objectsInTree.contains(obj)) {
                if (!objectExists(obj)) { r.warnings.add('A clone rule names "' + show(item) + '", but there is no object "' + obj + '" in this org.'); }
                continue;
            }
            for (String o : obj == null ? objectsInTree : new Set<String>{ obj }) {
                ObjInfo i = info(o);
                if (!i.d.fields.getMap().containsKey(fld)) {
                    if (obj != null) { r.warnings.add('A clone rule names "' + show(item) + '", but that field does not exist.'); }
                    continue;
                }
                Set<String> fields = withLinked(i, fld);
                if (fields.isEmpty()) {
                    Schema.DescribeFieldResult fd = i.d.fields.getMap().get(fld).getDescribe();
                    if (fd.isAccessible() && !fd.isAutoNumber() && !AUDIT_FIELDS.contains(fld)) {
                        r.warnings.add('A clone rule names ' + i.name + ' > ' + fd.getName() + ', which Salesforce fills in by itself. The rule has no effect: name the fields its value comes from instead.');
                    }
                    continue;
                }
                if (!r.neverByObject.containsKey(o)) { r.neverByObject.put(o, new Set<String>()); }
                r.neverByObject.get(o).addAll(fields);
            }
        }
    }

    /** A required field that is never copied needs a new value, or the save would fail. */
    private static void requireNeverFields(Resolved r) {
        Set<String> told = new Set<String>();
        for (Node n : r.nodes) {
            String o = n.objectName.toLowerCase();
            if ((n.depth == 0 && r.targetParentId != null) || n.sourceIds.isEmpty() || !r.neverByObject.containsKey(o)) { continue; }
            for (String f : r.neverByObject.get(o)) {
                Schema.DescribeFieldResult fd = info(o).settable.get(f);
                Boolean given = isGiven(info(o), r.setByObject.get(o), f) ||
                    (n.depth == 0 && isGiven(info(o), r.setByObject.get(ROOT), f));
                if (given || !isRequired(o, fd) || fd.getName() == n.parentField || told.contains(o + '.' + f)) { continue; }
                told.add(o + '.' + f);
                r.errors.add(info(o).name + ' > ' + fd.getName() + ' is required, but an admin rule never copies its value. Give it a new value with setFields.');
            }
        }
    }

    /** True when a setFields value is built from the source record's value. */
    private static Boolean usesSource(Schema.DescribeFieldResult fd, String raw) {
        String v = unquote(raw);
        return v.contains('{value}') || isOffset(fd.getSoapType(), v);
    }

    /** Preserve literal text such as "+1M". Only the original day syntax was reserved on every type. */
    private static Boolean isOffset(Schema.SoapType kind, String value) {
        String lower = value.toLowerCase();
        return (kind == Schema.SoapType.DATE || kind == Schema.SoapType.DATETIME || lower.endsWith('d')) &&
            OFFSET.matcher(lower).matches();
    }

    private static Boolean objectExists(String name) {
        try {
            return !Schema.describeSObjects(new List<String>{ name }).isEmpty();
        } catch (Exception e) {
            return false;
        }
    }

    /**
     * {Email} or [Email] asks for the value of another field, which setFields cannot do. Refused, because
     * it would be saved as that very text. Square brackets only count when they hold a field name.
     */
    private static String placeholderProblem(ObjInfo i, String raw) {
        Matcher m = Pattern.compile('([{\\[])\\s*!?\\s*([A-Za-z][\\w.]*)\\s*[}\\]]').matcher(unquote(raw));
        while (m.find()) {
            String name = m.group(2).toLowerCase();
            if (name == 'value') { continue; }
            String fld = name.contains('.') ? name.substringAfterLast('.') : name;
            if (m.group(1) == '{' || i.d.fields.getMap().containsKey(fld)) {
                return 'the value of another field cannot be put here. Only {value}, the source value of this same field, is filled in';
            }
        }
        return null;
    }

    /** Why a value cannot work for a field, as far as the schema can tell. Null when it looks fine. */
    private static String valueProblem(Schema.DescribeFieldResult fd, String raw) {
        String v = unquote(raw);
        if (isNullWord(raw)) {
            return fd.isNillable() ? null : 'the field is required and cannot be empty';
        }
        if (v.contains('{value}') && fd.getSoapType() != Schema.SoapType.STRING) { return '{value} only works in text fields'; }
        Object value;
        try {
            value = convert(fd, raw, null);
        } catch (Exception e) {
            return e.getMessage();
        }
        if (v.contains('{value}')) { return null; }
        if (fd.getSoapType() == Schema.SoapType.STRING && fd.getLength() > 0 && v.length() > fd.getLength()) {
            return 'it has ' + v.length() + ' characters and the field holds ' + fd.getLength();
        }
        if (fd.getType() == Schema.DisplayType.REFERENCE && !fd.getReferenceTo().contains(((Id) value).getSObjectType())) {
            return 'the Id belongs to another object';
        }
        if (fd.getType() == Schema.DisplayType.PICKLIST && fd.isRestrictedPicklist()) {
            List<String> active = new List<String>();
            for (Schema.PicklistEntry pe : fd.getPicklistValues()) {
                if (!pe.isActive()) { continue; }
                if (pe.getValue().equalsIgnoreCase(v)) { return null; }
                active.add(pe.getValue());
            }
            return 'it is not an active value. Active values: ' + String.join(active, ', ');
        }
        return null;
    }

    private static String ruleName(Resolved r, String obj, Schema.DescribeFieldResult fd) {
        return (obj == ROOT ? 'the record itself' : info(obj).name) + ' > ' + fd.getName();
    }

    private static Schema.DescribeFieldResult fieldFor(Resolved r, Set<String> objectsInTree, String inputName, String obj, String fld) {
        if (obj == ROOT && r.targetParentId != null) {
            r.errors.add(inputName + ' changes "' + fld + '" on the source record itself, but with targetParent that record is not copied. Write Object.Field to change the children.');
            return null;
        }
        if (obj != ROOT && !objectsInTree.contains(obj)) {
            r.errors.add(inputName + ' names object "' + obj + '", which is not part of this clone. Objects in this clone: ' + objectNames(r) + '.');
            return null;
        }
        ObjInfo i = info(obj == ROOT ? r.rootObject : obj);
        Schema.DescribeFieldResult fd = i.settable.get(fld);
        if (fd == null) {
            r.errors.add(inputName + ' names ' + i.name + ' > ' + fld + ', which does not exist or cannot be set when a record is created (formula, auto-number, system or read-only field).');
            return null;
        }
        if (obj != ROOT) {
            Boolean alwaysParent = true;
            for (Node n : r.nodes) {
                if (n.objectName.equalsIgnoreCase(obj) && n.parentField != fd.getName()) { alwaysParent = false; }
            }
            if (alwaysParent) {
                r.errors.add(inputName + ' names ' + i.name + ' > ' + fd.getName() + ', which links the copy to its new parent. The clone sets it. To copy children into another record, use targetParent.');
                return null;
            }
        }
        return fd;
    }

    private static String objectNames(Resolved r) {
        Set<String> names = new Set<String>();
        for (Node n : r.nodes) {
            if (n.depth > 0 || r.targetParentId == null) { names.add(n.objectName); }
        }
        return String.join(new List<String>(names), ', ');
    }

    private static Boolean isNullWord(String raw) {
        String v = unquote(raw);
        return String.isBlank(v) || v.equalsIgnoreCase('null');
    }

    /** Also turns [value] into {value}: a Coworker skill cannot carry curly braces in its text. */
    private static String unquote(String raw) {
        String v = raw == null ? '' : raw.trim().replaceAll('(?i)[\\[{]\\s*value\\s*[}\\]]', '{value}');
        if (v.length() >= 2 && ((v.startsWith('"') && v.endsWith('"')) || (v.startsWith('\'') && v.endsWith('\'')))) {
            v = v.substring(1, v.length() - 1);
        }
        return v;
    }

    /**
     * Turns the text of a setFields value into a field value.
     *   {value}   is replaced by the source record's value (text fields), e.g. "{value} (Copy)";
     *             [value] means the same
     *   +30d -2m +1y  moves a date or date/time by days, calendar months or calendar years
     *   today     on a date field
     *   null      empties the field
     */
    public static Object convert(Schema.DescribeFieldResult fd, String raw, Object sourceValue) {
        String v = unquote(raw);
        if (String.isBlank(v) || v.equalsIgnoreCase('null')) { return null; }
        Schema.SoapType st = fd.getSoapType();

        if (isOffset(st, v)) {
            if (st == Schema.SoapType.DATE || st == Schema.SoapType.DATETIME) {
                return new DateShift(v.toLowerCase()).move(sourceValue);
            }
            throw new PlanException('a shift like ' + v + ' only works on date and date/time fields');
        }
        if (v.contains('{value}')) {
            // Shorten the source text, not the addition, so "(Copy)" survives a long name.
            String source = sourceValue == null ? '' : String.valueOf(sourceValue);
            if (st == Schema.SoapType.STRING && fd.getLength() > 0) {
                source = source.left(Math.max(0, fd.getLength() - v.replace('{value}', '').length()));
            }
            v = v.replace('{value}', source);
            if (st == Schema.SoapType.STRING && fd.getLength() > 0) { v = v.left(fd.getLength()); }
        }
        if (st == Schema.SoapType.STRING) { return v; }
        if (st == Schema.SoapType.ID) { return Id.valueOf(v); }
        if (st == Schema.SoapType.BOOLEAN) {
            if (v.equalsIgnoreCase('true') || v.equalsIgnoreCase('false')) { return v.equalsIgnoreCase('true'); }
            throw new PlanException('use true or false');
        }
        if (st == Schema.SoapType.INTEGER) { return Integer.valueOf(v); }
        if (st == Schema.SoapType.DOUBLE) { return Decimal.valueOf(v); }
        if (st == Schema.SoapType.DATE) {
            return v.equalsIgnoreCase('today') ? Date.today() : Date.valueOf(v);
        }
        if (st == Schema.SoapType.DATETIME) {
            return (Datetime) JSON.deserialize('"' + v + '"', Datetime.class);
        }
        throw new PlanException('fields of this type cannot be set by the clone');
    }

    // ---------------------------------------------------------------------------------------
    // Templates: saved selections
    // ---------------------------------------------------------------------------------------

    /**
     * Puts a saved template under a request: the template's selections, with what the request itself says
     * on top. Where the two disagree, the request wins. Returns what is wrong with either text.
     */
    public static List<String> applyTemplate(Request req, Request tpl) {
        List<String> errors = new List<String>();
        Set<String> include = parseList(req.includeChildren);
        Set<String> exclude = parseList(req.excludeChildren);
        Set<String> clears = parseList(req.clearFields);
        Map<String, String> sets = parsePairs(req.setFields, 'setFields', errors);
        Map<String, String> filters = parsePairs(req.childFilters, 'childFilters', errors);
        Set<String> tInclude = parseList(tpl.includeChildren);
        Set<String> tExclude = parseList(tpl.excludeChildren);
        Set<String> tClears = parseList(tpl.clearFields);
        Map<String, String> tSets = parsePairs(tpl.setFields, 'setFields', errors);
        Map<String, String> tFilters = parsePairs(tpl.childFilters, 'childFilters', errors);

        // What the request leaves out is not brought back by the template, with everything below it.
        Set<String> gone = new Set<String>();
        for (String p : tInclude) { if (isUnder(p, exclude)) { gone.add(p); } }
        for (String p : tFilters.keySet()) { if (isUnder(p, exclude)) { gone.add(p); } }
        tInclude.removeAll(gone);
        for (String p : gone) { tFilters.remove(p); }
        // And what the request copies or changes is not left out by the template. A star makes no
        // difference to a name: Cases* and Cases are the same list.
        Set<String> wanted = new Set<String>();
        for (String p : include) { wanted.add(unstar(p)); }
        for (String p : filters.keySet()) { wanted.add(unstar(p)); }
        for (String p : new List<String>(tExclude)) { if (wanted.contains(unstar(p))) { tExclude.remove(p); } }
        for (String p : new List<String>(tFilters.keySet())) {
            for (String q : filters.keySet()) { if (p != q && unstar(p) == unstar(q)) { tFilters.remove(p); } }
        }
        // The lists the template copies although automation fills them, unless the request leaves them out.
        Set<String> accept = parseList(req.acceptAutomation);
        for (String p : parseList(tpl.acceptAutomation)) { if (!isUnder(p, exclude)) { accept.add(p); } }
        tClears.removeAll(sets.keySet());
        for (String f : clears) { tSets.remove(f); }

        req.templateRules = new Set<String>();
        for (String f : tClears) { if (!clears.contains(f)) { req.templateRules.add(f); } }
        for (String f : tSets.keySet()) { if (!sets.containsKey(f)) { req.templateRules.add(f); } }

        include.addAll(tInclude);
        exclude.addAll(tExclude);
        clears.addAll(tClears);
        tSets.putAll(sets);
        tFilters.putAll(filters);
        req.includeChildren = String.join(new List<String>(include), ', ');
        req.excludeChildren = String.join(new List<String>(exclude), ', ');
        req.clearFields = String.join(new List<String>(clears), ', ');
        req.setFields = joinPairs(tSets);
        req.childFilters = joinPairs(tFilters);
        req.acceptAutomation = String.join(new List<String>(accept), ', ');
        return errors;
    }

    /** True when a path is one of these, lies below one of them, or ends the way one of them does (ContactRoles). */
    private static Boolean isUnder(String starredPath, Set<String> paths) {
        String path = unstar(starredPath);
        for (String starredOne : paths) {
            String x = unstar(starredOne);
            if (path == x || path.startsWith(x + '.')) { return true; }
            if (!x.contains('.') && x.length() > 4 && ending(path).endsWith(ending(x))) { return true; }
        }
        return false;
    }

    private static String joinPairs(Map<String, String> pairs) {
        List<String> out = new List<String>();
        for (String k : pairs.keySet()) { out.add(k + '=' + pairs.get(k)); }
        return String.join(out, '; ');
    }

    /** The selections of a plan in one line, for a list of templates. Null when it selects nothing. */
    public static String selections(Request q) {
        List<String> skip = new List<String>();
        List<String> parts = new List<String>();
        if (String.isNotBlank(q.includeChildren)) { parts.add('copies also ' + show(q.includeChildren.trim())); }
        if (String.isNotBlank(q.excludeChildren)) { parts.add('leaves out ' + show(q.excludeChildren.trim())); }
        if (String.isNotBlank(q.clearFields)) { parts.add('does not copy the fields ' + show(q.clearFields.trim())); }
        Map<String, String> sets = parsePairs(q.setFields, 'setFields', skip);
        for (String k : sets.keySet()) {
            parts.add(k == ALL_DATES ? 'shifts all copied dates by ' + sets.get(k) : 'sets ' + show(k) + ' to ' + sets.get(k));
        }
        Map<String, String> filters = parsePairs(q.childFilters, 'childFilters', skip);
        for (String k : filters.keySet()) { parts.add('copies ' + show(k) + ' only where ' + filters.get(k)); }
        if (String.isNotBlank(q.acceptAutomation)) { parts.add('copies ' + show(q.acceptAutomation.trim()) + ' although automation makes records there'); }
        return parts.isEmpty() ? null : String.join(parts, '; ');
    }

    // ---------------------------------------------------------------------------------------
    // Summary for the user
    // ---------------------------------------------------------------------------------------

    public static String summary(Resolved r) {
        // The levels of a list that is copied at all levels are one line.
        Map<String, Integer> sums = new Map<String, Integer>();
        Map<String, Integer> levels = new Map<String, Integer>();
        Map<String, Integer> taken = new Map<String, Integer>();
        Map<String, Integer> ofEmails = new Map<String, Integer>();
        Map<String, Integer> unfit = new Map<String, Integer>();
        List<String> out = new List<String>();
        List<String> missing = notCopied(r);
        // Every list was looked at, whatever a condition leaves out of it.
        Boolean allLists = missing.isEmpty();
        for (Node n : r.nodes) {
            String listPath = listOf(r, n);
            String key = n.path.toLowerCase();
            bump(sums, listPath, n.sourceIds.size());
            if (!n.sourceIds.isEmpty()) { bump(levels, listPath, 1); }
            if (r.takenCount.containsKey(key)) { bump(taken, listPath, r.takenCount.get(key)); }
            if (r.emailTasks.containsKey(key)) { bump(ofEmails, listPath, r.emailTasks.get(key)); }
            if (r.filteredOut.containsKey(key)) { bump(unfit, listPath, r.filteredOut.get(key)); }
            if (n.filter != null) { addOnce(missing, 'the records that do not fit a condition, and what hangs only under them'); }
        }
        // A plan that cannot be used has no numbers worth a first line.
        if (r.errors.isEmpty()) { out.add(headline(r, levels.size() - 1, missing)); }
        out.add('Source: ' + r.rootObject + (r.rootName != null ? ' "' + r.rootName + '"' : '') + ' (' + r.sourceId + ')');
        if (String.isNotBlank(r.request.template)) {
            Boolean isDefault = r.request.templateIsDefault == true;
            out.add('Template: "' + r.request.template + '"' + (isDefault ? ', the default for ' + r.rootObject + ' records, set by an admin' : '') +
                '. Its selections are part of this plan; what the request asked on top of it wins.' +
                (isDefault ? ' The request named no template. To clone without this one, ask for no template.' : ''));
        }
        if (r.targetParentId != null) {
            out.add('The source record itself is NOT copied. Its children are copied into the existing record ' + r.targetParentId + '.');
        }
        out.add(r.errors.isEmpty() ? 'What will be copied:' : 'Records found:');
        Set<String> shown = new Set<String>();
        for (Node n : r.nodes) {
            if (n.depth == 0) {
                if (r.targetParentId == null) { out.add('- ' + n.objectName + ': 1 (the record itself)'); }
                continue;
            }
            String listPath = listOf(r, n);
            if (!shown.add(listPath)) { continue; }
            Integer levelCount = levels.containsKey(listPath) ? levels.get(listPath) : 0;
            // With everything asked for, a list needs no word on why it is in the plan.
            String tag = !n.byDefault ? (r.deepPaths.contains(listPath.toLowerCase()) ? ' [requested, all levels]' : ' [requested]') :
                (r.everything ? '' : ' [included by default, can be left out]');
            out.add('- ' + show(listPath) + ' (' + n.objectName + '): ' + sums.get(listPath) + (levelCount > 1 ? ' in ' + levelCount + ' levels' : '') +
                why(r, n, sums.get(listPath), taken.get(listPath), ofEmails.get(listPath)) + tag +
                (n.filter == null ? '' : ' [filter: ' + n.filter +
                    (unfit.containsKey(listPath) ? '; NOT copied because they do not fit: ' + unfit.get(listPath) : '') + ']') +
                (n.accepted == true ? ' [copied although automation makes records here]' : ''));
        }
        if (!r.alsoReached.isEmpty()) {
            out.add('A record that two lists lead to is copied once. These lists also lead to records the plan already has, and those are not copied a second time: ' +
                shortList(r.alsoReached, 20) + '.');
        }
        List<String> leftToEmails = new List<String>();
        for (Node n : r.nodes) {
            String listPath = listOf(r, n);
            if (ofEmails.containsKey(listPath) && sums.get(listPath) > 0) { addOnce(leftToEmails, show(listPath) + ' (' + ofEmails.get(listPath) + ')'); }
        }
        if (!leftToEmails.isEmpty()) {
            out.add('Salesforce makes the task of a copied email itself. So the tasks of the copied emails, and what hangs under them, are not copied: ' +
                shortList(leftToEmails, 20) + '.');
        }
        if (r.everything && allLists && r.errors.isEmpty()) {
            // The kinds of record people ask about that turned up nowhere: said here, so that nobody has to guess.
            List<String> none = new List<String>();
            Set<String> found = new Set<String>();
            if (!r.emailTasks.isEmpty()) { found.add('Task'); }
            for (Node n : r.nodes) { if (!n.sourceIds.isEmpty()) { found.add(n.objectName); } }
            for (String o : ASKED_ABOUT.keySet()) {
                if (r.lookedFor.contains(o) && !found.contains(o)) { none.add(ASKED_ABOUT.get(o)); }
            }
            if (!none.isEmpty()) { out.add('Looked for at every level and found none: ' + String.join(none, ', ') + '.'); }
        }

        if (r.background) {
            out.add('');
            out.add('How it runs: in the background, in parts, because it is too large for one go. This takes some minutes. ' +
                'Until it is done, the copy can be seen but is not complete, so nobody should work on it yet. If a part fails, the records made so far ' +
                'are deleted again, together with anything that was added below them in the meantime. Records that automation made elsewhere, ' +
                'and messages it has already sent, are not taken back.');
        }

        if (r.stoppedBy != null) {
            out.add('');
            out.add('NOT copied, because the plan stops at ' + r.stoppedBy + ':');
            for (String name : r.notReached) { out.add('- ' + name + ': holds records'); }
            if (!r.notLookedBelow.isEmpty()) {
                out.add('- Not looked at: what lies below ' + shortList(r.notLookedBelow, 25) + '. Whether records lie there is not known.');
            }
            out.add(r.stopAdvice);
        }
        if (!r.available.isEmpty()) {
            out.add('');
            out.add(r.everything ? 'Related records that exist but are NOT copied, because the request leaves them out:' :
                'Related records that exist but are NOT included (name the path in includeChildren to copy them):');
            for (String a : r.available) { out.add('- ' + a); }
        }
        if (!r.unchecked.isEmpty()) {
            out.add('');
            out.add('Related lists that could not be checked for records. They are NOT copied:');
            for (String name : r.unchecked) { out.add('- ' + name); }
        }

        List<String> fieldLines = new List<String>();
        ruleLines(r, ROOT, info(r.rootObject), 'the record itself', fieldLines);
        if (r.dateShift != null && r.errors.isEmpty()) { dateLines(r, fieldLines); }
        Map<String, Integer> perObject = new Map<String, Integer>();
        for (Node n : r.nodes) {
            if (n.depth == 0 && r.targetParentId != null) { continue; }
            String key = n.objectName.toLowerCase();
            perObject.put(key, (perObject.containsKey(key) ? perObject.get(key) : 0) + n.sourceIds.size());
        }
        for (String key : perObject.keySet()) {
            ObjInfo i = info(key);
            Integer c = perObject.get(key);
            ruleLines(r, key, i, i.name + (c > 1 ? ' (all ' + c + ')' : ''), fieldLines);
            Map<String, String> sets = r.setByObject.get(key);
            if (startsAsDraft(i.name) && (sets == null || !sets.containsKey('status'))) {
                fieldLines.add('- ' + i.name + ' > Status: copies start as a draft (Salesforce itself cannot create an activated ' + i.d.getLabel().toLowerCase() + ')');
            }
            List<String> auto = new List<String>();
            for (String f : i.autoCleared) {
                if ((sets == null || !sets.containsKey(f.toLowerCase())) &&
                    (!r.neverByObject.containsKey(key) || !r.neverByObject.get(key).contains(f.toLowerCase()))) { auto.add(f); }
            }
            if (!auto.isEmpty()) {
                fieldLines.add('- ' + i.name + ': left empty automatically (unique or external ID): ' + shortList(auto));
            }
            if (!i.noAccess.isEmpty()) {
                fieldLines.add('- ' + i.name + ': NOT copied because you cannot read or set them: ' + shortList(i.noAccess));
            }
        }
        out.add('');
        out.add('Fields: every other field you can set is copied as it is' +
            (r.neverByObject.isEmpty() ? '.' : ', except the fields under Admin rules, which are NOT copied.'));
        out.addAll(fieldLines);

        List<String> adminLines = new List<String>();
        for (String line : r.blockedPaths.values()) { adminLines.add('- ' + line); }
        for (String o : r.neverByObject.keySet()) {
            List<String> names = new List<String>();
            for (String f : r.neverByObject.get(o)) { names.add(info(o).settable.get(f).getName()); }
            adminLines.add('- ' + info(o).name + ': NOT copied, fixed by an admin: ' + String.join(names, ', '));
        }
        if (!adminLines.isEmpty()) {
            out.add('');
            out.add('Admin rules (they cannot be lifted in a request):');
            out.addAll(adminLines);
        }

        List<String> automation = automationLines(r);
        if (!automation.isEmpty()) {
            out.add('');
            out.add('Automation that runs when these records are saved (it treats the copies as new, real records):');
            out.addAll(automation);
        }
        if (!r.alsoLinked.isEmpty()) {
            out.add('');
            out.add('Also linked to existing records (normal for a copy; exclude the path if it is not wanted):');
            for (String a : r.alsoLinked) { out.add('- ' + a); }
        }
        if (!r.warnings.isEmpty()) {
            out.add('');
            out.add('Warnings:');
            for (String w : r.warnings) { out.add('- ' + w); }
        }
        return String.join(out, '\n');
    }

    /** The list a level belongs to: its own path, or the path of the list it is a level of. */
    private static String listOf(Resolved r, Node n) {
        return r.canonOf.containsKey(n.path) ? r.canonOf.get(n.path) : n.path;
    }

    /**
     * The first line of a plan: how much is copied, and how much is not and why. A reader who stops after
     * one line must not take a part for the whole.
     */
    private static String headline(Resolved r, Integer lists, List<String> missing) {
        Integer related = r.total - (r.targetParentId == null ? 1 : 0);
        String line = some(r.total * r.copies, 'record') + ' will be created' + (r.copies > 1 ? ' (' + r.copies + ' copies of ' + r.total + ')' : '');
        if (r.targetParentId != null) {
            line += ', from ' + some(lists, 'related list') + ', in the existing record ' + r.targetParentId + '.';
        } else if (related == 0) {
            line += ': the record itself, and no related records.';
        } else {
            line += ': the record itself and ' + related + ' from ' + some(lists, 'related list') + '.';
        }
        // The request wanted something left out that is no list here: the plan is not what was asked for.
        if (!r.unplaced.isEmpty()) {
            line += ' Nothing was left out for "' + String.join(r.unplaced, '", "') + '": no list of this plan has that name.';
        }
        if (!missing.isEmpty()) { return line + ' NOT copied: ' + String.join(missing, '; ') + '. The lists are named below.'; }
        if (r.everything) { return line + ' That is everything below the record, at every level: no other related list that can be copied holds records.'; }
        // Below the level limit nobody looked for lists the plan does not want.
        for (Node n : r.nodes) {
            if (n.depth >= r.request.maxDepth && !n.sourceIds.isEmpty()) { return line; }
        }
        return line + ' No other related list that can be copied holds records.';
    }

    /** What the plan does not copy: each kind with its reason, and how many lists it is about. */
    private static List<String> notCopied(Resolved r) {
        List<String> out = new List<String>();
        if (r.stoppedBy != null) { out.add(stopLine(r)); }
        if (!r.available.isEmpty()) {
            out.add(some(r.available.size(), 'list') + ' with records that ' + (r.everything ? 'the request leaves out' : 'this plan does not include'));
        }
        if (!r.below.isEmpty() || !r.belowUnknown.isEmpty()) {
            out.add('what lies more than ' + r.request.maxDepth + ' levels below the record, the limit for one clone');
        }
        if (!r.blockedPaths.isEmpty()) { out.add(some(r.blockedPaths.size(), 'list') + ' that an admin rule never copies'); }
        if (!r.hidden.isEmpty()) { out.add('records you do not have access to in ' + some(r.hidden.size(), 'list')); }
        if (!r.unchecked.isEmpty() || r.unseenUnchecked > 0) { out.add('lists that could not be checked'); }
        return out;
    }

    /** Where a plan of everything stopped, and what that leaves out. */
    private static String stopLine(Resolved r) {
        return 'the plan stops at ' + r.stoppedBy +
            (r.notReached.isEmpty() ? '' : ', which leaves out ' + some(r.notReached.size(), 'list') + ' with records') +
            (r.notLookedBelow.isEmpty() ? '' : ', and did not look below ' + r.notLookedBelow.size() + ' of its lists');
    }

    /** What people ask about a copy of everything, in their words. */
    private static final Map<String, String> ASKED_ABOUT = new Map<String, String>{
        'ContentDocumentLink' => 'files', 'Attachment' => 'attachments', 'Note' => 'notes',
        'Task' => 'tasks', 'Event' => 'events', 'EmailMessage' => 'emails'
    };

    /**
     * Why a list of the plan copies nothing: a zero without its reason gets one made up. A list that copies
     * records carries its number and no more, so that the numbers of the lists add up to the total.
     */
    private static String why(Resolved r, Node n, Integer copied, Integer taken, Integer ofEmails) {
        if (copied != 0) { return ''; }
        List<String> reasons = new List<String>();
        if (taken != null) { reasons.add(taken + ' already in the plan ' + takenWhere(r, n.path.toLowerCase())); }
        if (ofEmails != null) {
            reasons.add(ofEmails + (n.objectName == 'Task' ? ' are tasks of copied emails, and Salesforce makes the task of an email itself' :
                ' hang under tasks of copied emails, which are not copied'));
        }
        if (reasons.isEmpty()) { reasons.add(n.filter != null ? 'no record fits the filter' : 'no records'); }
        return ', nothing to copy: ' + String.join(reasons, '; ');
    }

    /** Where the plan has the records that a second list also leads to. */
    private static String takenWhere(Resolved r, String key) {
        String first = r.takenBy.get(key);
        return first == null ? 'under another list' : (first == '' ? 'as the record itself' : 'under ' + show(first));
    }

    private static void addOnce(List<String> lines, String line) {
        if (!lines.contains(line)) { lines.add(line); }
    }

    private static void bump(Map<String, Integer> counts, String key, Integer more) {
        counts.put(key, (counts.containsKey(key) ? counts.get(key) : 0) + more);
    }

    /** "1 list", "3 lists" */
    private static String some(Integer count, String noun) {
        return count + ' ' + noun + (count == 1 ? '' : 's');
    }

    /** Show only populated dates when there is room to count them. A wide plan still names every
     * eligible field, explicitly conditional on it having a value. No extra queries at run time. */
    private static void dateLines(Resolved r, List<String> lines) {
        Map<String, List<Id>> byScope = new Map<String, List<Id>>();
        for (Node n : r.nodes) {
            String scope = n.depth == 0 ? ROOT : n.objectName.toLowerCase();
            if (!r.shiftFields.containsKey(scope) || r.shiftFields.get(scope).isEmpty()) { continue; }
            if (!byScope.containsKey(scope)) { byScope.put(scope, new List<Id>()); }
            byScope.get(scope).addAll(n.sourceIds);
        }
        List<String> changes = new List<String>();
        for (String scope : byScope.keySet()) {
            ObjInfo i = info(scope == ROOT ? r.rootObject : scope);
            List<String> fields = new List<String>();
            for (String f : r.shiftFields.get(scope)) { fields.add(i.settable.get(f).getName()); }
            fields.sort();
            List<Id> ids = byScope.get(scope);
            Map<String, Integer> counts = populatedDates(i, fields, ids);
            List<String> moved = new List<String>();
            for (String f : fields) {
                if (counts == null) { moved.add(f); }
                else if (counts.containsKey(f)) { moved.add(f + ' (' + counts.get(f) + ')'); }
            }
            if (moved.isEmpty()) { continue; }
            String who = i.name;
            if (i.name == r.rootObject && r.targetParentId == null && byScope.containsKey(i.name.toLowerCase())) {
                who += scope == ROOT ? ' (record itself)' : ' (children)';
            }
            changes.add(who + ' > ' + String.join(moved, ', ') + (counts == null ? ' (when populated, counts unavailable)' : ''));
        }
        changes.sort();
        lines.add('- All dates ' + r.dateShift.label() + (changes.isEmpty() ?
            ': no eligible dates have values to move.' :
            ' on each copy, empty fields stay empty. ' + String.join(changes, '; ') + '.'));
    }

    private static Map<String, Integer> populatedDates(ObjInfo i, List<String> fields, List<Id> ids) {
        if (Limits.getQueries() >= CHECK_BUDGET || cpuSpent() ||
            Limits.getQueryRows() + ids.size() > Limits.getLimitQueryRows() - ROW_MARGIN) { return null; }
        Map<String, Integer> counts = new Map<String, Integer>();
        try {
            for (SObject row : Database.queryWithBinds(
                    'SELECT ' + String.join(fields, ', ') + ' FROM ' + i.name + ' WHERE Id IN :ids',
                    new Map<String, Object>{ 'ids' => ids }, AccessLevel.USER_MODE)) {
                for (String field : fields) { if (row.get(field) != null) { bump(counts, field, 1); } }
            }
        } catch (QueryException e) {
            return null;
        }
        return counts;
    }

    private static void ruleLines(Resolved r, String key, ObjInfo i, String who, List<String> lines) {
        Map<String, String> sets = r.setByObject.get(key);
        Set<String> clears = r.clearByObject.get(key);
        // What is said about the record itself holds there; a rule for its object is for the other records.
        Set<String> own = new Set<String>();
        if (key != ROOT && key == r.rootObject.toLowerCase() && r.targetParentId == null) {
            if (r.clearByObject.containsKey(ROOT)) { own.addAll(r.clearByObject.get(ROOT)); }
            if (r.setByObject.containsKey(ROOT)) { own.addAll(r.setByObject.get(ROOT).keySet()); }
        }
        String others = who + ' other than the record itself';
        if (sets != null) {
            for (String f : sets.keySet()) {
                lines.add('- ' + (own.contains(f) ? others : who) + ' > ' + i.settable.get(f).getName() + ' is set to: ' + sets.get(f));
                for (String old : replacedBy(i, f)) {
                    if (f.contains('country') && old.contains('state') && i.settable.containsKey(old) && (clears == null || !clears.contains(old)) &&
                        !sets.containsKey(old) && !sets.containsKey(old.contains('statecode') ? old.replace('statecode', 'state') : old.replace('state', 'statecode'))) {
                        lines.add('- ' + who + ' > ' + i.settable.get(old).getName() + ' is not copied, because the country changes');
                    }
                }
            }
        }
        if (clears != null) {
            for (String f : clears) {
                if (sets != null && sets.containsKey(f)) { continue; }
                Schema.DescribeFieldResult fd = i.settable.get(f);
                lines.add('- ' + (own.contains(f) ? others : who) + ' > ' + fd.getName() + (hasDefault(fd) ?
                    ' is not copied (requested); Salesforce gives it its default value' : ' is left empty (requested)'));
            }
        }
    }

    private static String shortList(List<String> names) {
        return shortList(names, 8);
    }

    private static String shortList(List<String> names, Integer most) {
        if (names.size() <= most) { return String.join(names, ', '); }
        List<String> firstOnes = new List<String>();
        for (Integer i = 0; i < most; i++) { firstOnes.add(names[i]); }
        return String.join(firstOnes, ', ') + ' and ' + (names.size() - most) + ' more';
    }

    /** Active triggers and record-triggered flows per object in the plan. A fact, not a judgement. */
    private static List<String> automationLines(Resolved r) {
        List<String> lines = new List<String>();
        try {
            Set<String> names = new Set<String>();
            for (Node n : r.nodes) {
                if (!n.sourceIds.isEmpty() && !(n.depth == 0 && r.targetParentId != null)) { names.add(n.objectName); }
            }
            Map<String, String> nameByKey = new Map<String, String>();
            for (String n : names) { nameByKey.put(n.toLowerCase(), n); }
            for (EntityDefinition e : [SELECT DurableId, QualifiedApiName FROM EntityDefinition
                                       WHERE QualifiedApiName IN :names WITH SYSTEM_MODE]) {
                nameByKey.put(e.DurableId.toLowerCase(), e.QualifiedApiName);
            }
            Map<String, Integer> triggers = new Map<String, Integer>();
            Map<String, Integer> flows = new Map<String, Integer>();
            for (ApexTrigger t : [SELECT TableEnumOrId FROM ApexTrigger
                                  WHERE Status = 'Active' AND TableEnumOrId IN :nameByKey.keySet() WITH SYSTEM_MODE]) {
                String o = nameByKey.get(t.TableEnumOrId.toLowerCase());
                if (o != null) { triggers.put(o, (triggers.containsKey(o) ? triggers.get(o) : 0) + 1); }
            }
            for (FlowDefinitionView f : [SELECT TriggerObjectOrEventId FROM FlowDefinitionView
                                         WHERE IsActive = true AND TriggerType IN ('RecordAfterSave', 'RecordBeforeSave')
                                         AND TriggerObjectOrEventId IN :nameByKey.keySet() WITH SYSTEM_MODE]) {
                String o = nameByKey.get(f.TriggerObjectOrEventId.toLowerCase());
                if (o != null) { flows.put(o, (flows.containsKey(o) ? flows.get(o) : 0) + 1); }
            }
            for (String o : names) {
                Integer t = triggers.containsKey(o) ? triggers.get(o) : 0;
                Integer f = flows.containsKey(o) ? flows.get(o) : 0;
                if (t + f > 0) {
                    lines.add('- ' + o + ': ' + t + (t == 1 ? ' Apex trigger, ' : ' Apex triggers, ') + f + (f == 1 ? ' record-triggered flow' : ' record-triggered flows'));
                }
            }
        } catch (Exception e) {
            lines.clear();
        }
        return lines;
    }

    // ---------------------------------------------------------------------------------------
    // Small parsers
    // ---------------------------------------------------------------------------------------

    /**
     * How a path or Object.Field is written in text a person reads. The agent platform masks
     * anything shaped like a web address in replies, and Account.Name or Contacts.Events are
     * shaped like one, so text uses " > " instead of the dot. Inputs accept both.
     */
    public static String show(String dotted) {
        return dotted == null ? '' : dotted.replace('.', ' > ');
    }

    private static String unshow(String text) {
        return text == null ? null : text.replaceAll('\\s*[.>]\\s*', '.');
    }

    /** First token that is a real record Id, so a pasted Lightning URL works too. */
    public static Id findId(String text) {
        if (String.isBlank(text)) { return null; }
        for (String tok : text.split('[^a-zA-Z0-9]+')) {
            if (tok.length() != 15 && tok.length() != 18) { continue; }
            try {
                Id candidate = Id.valueOf(tok);
                if (candidate.getSObjectType() != null) { return candidate; }
            } catch (Exception e) {
                continue;
            }
        }
        return null;
    }

    /** "A, B; C" -> lower-case set. The words default and none mean "nothing extra". */
    private static Set<String> parseList(String text) {
        Set<String> out = new Set<String>();
        if (String.isBlank(text)) { return out; }
        for (String s : text.split('[,;\\n]+')) {
            String v = unshow(s.trim().toLowerCase());
            if (v != '' && v != 'default' && v != 'none') { out.add(v); }
        }
        return out;
    }

    /**
     * "Key=value; Key=value" -> map with lower-case keys. Values keep their case.
     * A piece after a semicolon or line break that does not start like "Key=" belongs to the
     * value before it, so text that contains a semicolon is not cut off.
     */
    private static Map<String, String> parsePairs(String text, String inputName, List<String> errors) {
        Map<String, String> out = new Map<String, String>();
        if (String.isBlank(text)) { return out; }
        // The name of a list may carry a star (Cases*), see canonical.
        String name = inputName == 'childFilters' ? '\\w+(?:\\s*\\*)?' : '\\w+';
        Pattern start = Pattern.compile('(?s)^\\s*(' + name + '(?:\\s*[.>]\\s*' + name + ')*)\\s*' + (inputName == 'childFilters' ? '[=:]' : '=') + '(.*)$');
        String key;
        for (String piece : text.split('(?<=[;\\n])')) {
            Matcher m = start.matcher(piece);
            if (m.matches()) {
                key = unshow(m.group(1).toLowerCase());
                if (out.containsKey(key)) { errors.add(inputName + ' names "' + show(key) + '" twice.'); }
                out.put(key, m.group(2));
            } else if (key != null) {
                out.put(key, out.get(key) + piece);
            } else if (String.isNotBlank(piece.replace(';', ''))) {
                errors.add(inputName + ': "' + piece.trim() + '" is not a name=value pair.');
            }
        }
        for (String k : out.keySet()) {
            String v = out.get(k).trim();
            while (v.endsWith(';')) { v = v.removeEnd(';').trim(); }
            out.put(k, v);
            if (v == '' && inputName == 'childFilters') { errors.add('childFilters: "' + show(k) + '" has no condition.'); }
        }
        return out;
    }
}
