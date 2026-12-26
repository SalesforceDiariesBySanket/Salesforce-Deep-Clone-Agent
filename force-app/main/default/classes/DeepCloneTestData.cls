/** Records and calls shared by the deep clone tests. Standard objects only, so the tests run in any org. */
@isTest
public class DeepCloneTestData {
    public static final String OPEN_STAGE = stage(false);
    public static final String WON_STAGE = stage(true);

    private static String stage(Boolean won) {
        return [SELECT ApiName FROM OpportunityStage WHERE IsActive = true AND IsClosed = :won AND IsWon = :won LIMIT 1].ApiName;
    }

    /** Test data must not depend on the org's duplicate rules. */
    public static void save(List<SObject> rows) {
        Database.DMLOptions opts = new Database.DMLOptions();
        opts.DuplicateRuleHeader.allowSave = true;
        opts.optAllOrNone = true;
        Database.insert(rows, opts);
    }

    /** One account with 2 contacts (one reports to the other), an open and a won opportunity, 2 cases (parent and child). */
    public static Account accountTree() {
        Account a = new Account(Name = 'Clone Source', Phone = '555-0100', Description = 'Original');
        save(new List<SObject>{ a });
        Contact boss = new Contact(FirstName = 'Ann', LastName = 'Boss', AccountId = a.Id, Email = 'ann@example.com');
        save(new List<SObject>{ boss });
        save(new List<SObject>{
            new Contact(FirstName = 'Bob', LastName = 'Worker', AccountId = a.Id, Email = 'bob@example.com', ReportsToId = boss.Id),
            new Opportunity(Name = 'Open deal', AccountId = a.Id, StageName = OPEN_STAGE, CloseDate = Date.newInstance(2030, 1, 31), Amount = 100),
            new Opportunity(Name = 'Won deal', AccountId = a.Id, StageName = WON_STAGE, CloseDate = Date.newInstance(2030, 2, 28), Amount = 200)
        });
        Case parent = new Case(AccountId = a.Id, Subject = 'Parent case');
        save(new List<SObject>{ parent });
        save(new List<SObject>{ new Case(AccountId = a.Id, Subject = 'Child case', ParentId = parent.Id) });
        return a;
    }

    /** An activated contract with one draft order. */
    public static void contractWithOrder(Id accountId) {
        Contract c = new Contract(AccountId = accountId, StartDate = Date.newInstance(2030, 1, 1), ContractTerm = 12);
        insert c;
        c.Status = [SELECT ApiName FROM ContractStatus WHERE StatusCode = 'Activated' LIMIT 1].ApiName;
        update c;
        insert new Order(AccountId = accountId, ContractId = c.Id, EffectiveDate = Date.newInstance(2030, 2, 1),
            Status = [SELECT ApiName FROM OrderStatus WHERE StatusCode = 'Draft' LIMIT 1].ApiName);
    }

    /**
     * The admin settings a test runs under, in place of the org's own Deep Clone Settings: how many
     * levels below the record a clone may copy. The other limits are wide enough not to matter (500
     * records, 25 lists, background above 500); a test that is about one of them changes it with
     * records, lists or backgroundAbove.
     */
    public static void levels(Integer levels) {
        DeepClonePlan.settingsForTest = new Deep_Clone_Settings__c(Max_Levels__c = levels,
            Max_Records__c = 500, Max_Lists__c = 25, Background_Above__c = 500);
    }

    private static Deep_Clone_Settings__c current() {
        if (DeepClonePlan.settingsForTest == null) { levels(3); }
        return DeepClonePlan.settingsForTest;
    }

    public static void records(Integer n) { current().Max_Records__c = n; }
    public static void lists(Integer n) { current().Max_Lists__c = n; }
    public static void backgroundAbove(Integer n) { current().Background_Above__c = n; }

    /** A request under three levels, unless the test has set its own settings. */
    public static DeepClonePreview.Request request(Id sourceId) {
        DeepClonePreview.Request q = new DeepClonePreview.Request();
        q.sourceRecord = sourceId;
        if (DeepClonePlan.settingsForTest == null) { levels(3); }
        return q;
    }

    public static DeepClonePreview.Response preview(DeepClonePreview.Request q) {
        if (DeepClonePlan.rulesForTest == null) { DeepClonePlan.rulesForTest = new List<Clone_Rule__mdt>(); }
        return DeepClonePreview.preview(new List<DeepClonePreview.Request>{ q })[0];
    }

    public static DeepCloneRun.Response run(String jobNumber, Integer minReadSeconds) {
        DeepCloneRun.Request q = new DeepCloneRun.Request();
        q.jobNumber = jobNumber;
        q.draftValidMinutes = 60;
        q.minReadSeconds = minReadSeconds;
        return DeepCloneRun.run(new List<DeepCloneRun.Request>{ q })[0];
    }

    /** Asks to go on with a job that was started before. */
    public static DeepCloneRun.Response continueJob(String jobNumber) {
        DeepCloneRun.Request q = new DeepCloneRun.Request();
        q.jobNumber = jobNumber;
        q.draftValidMinutes = 60;
        q.minReadSeconds = 0;
        q.operation = 'continue';
        return DeepCloneRun.run(new List<DeepCloneRun.Request>{ q })[0];
    }

    /** Previews and runs a plan that is expected to work, and returns the Id of the new record, if there is one. */
    public static Id cloneIt(DeepClonePreview.Request q) {
        DeepClonePreview.Response p = preview(q);
        Assert.isTrue(p.ok, 'The preview should be valid: ' + p.summary);
        DeepCloneRun.Response r = run(p.jobNumber, 0);
        Assert.areEqual('Done', r.status, r.resultMessage);
        return String.isBlank(r.newRecordId) ? null : (Id) r.newRecordId;
    }

    public static DeepCloneStatus.Response check(String jobNumber) {
        DeepCloneStatus.Request q = new DeepCloneStatus.Request();
        q.jobNumber = jobNumber;
        return DeepCloneStatus.check(new List<DeepCloneStatus.Request>{ q })[0];
    }

    public static DeepCloneTemplate.Response saveTemplate(String jobNumber, String name, Boolean replace) {
        DeepCloneTemplate.Request q = new DeepCloneTemplate.Request();
        q.operation = 'save';
        q.jobNumber = jobNumber;
        q.templateName = name;
        q.replaceExisting = replace;
        return DeepCloneTemplate.handle(new List<DeepCloneTemplate.Request>{ q })[0];
    }

    public static DeepCloneTemplate.Response listTemplates(String forObject) {
        DeepCloneTemplate.Request q = new DeepCloneTemplate.Request();
        q.operation = 'list';
        q.forObject = forObject;
        return DeepCloneTemplate.handle(new List<DeepCloneTemplate.Request>{ q })[0];
    }

    /** An active user without admin rights. Found by permission, because profile names are translated. */
    public static User standardUser() {
        return userWith([SELECT Id FROM Profile WHERE UserType = 'Standard' AND PermissionsModifyAllData = false AND PermissionsViewAllData = false
                         AND Id IN (SELECT ProfileId FROM PermissionSet WHERE IsOwnedByProfile = true AND PermissionsEditTask = true)
                         AND UserLicense.LicenseDefinitionKey = 'SFDC' ORDER BY CreatedDate LIMIT 1].Id);
    }

    /** A user who may work with accounts and with nothing else. */
    public static User accountOnlyUser() {
        Set<Id> withAccess = new Set<Id>();
        for (ObjectPermissions op : [SELECT ParentId FROM ObjectPermissions WHERE SobjectType IN ('Account', 'Contact') AND PermissionsRead = true]) { withAccess.add(op.ParentId); }
        User u = userWith([SELECT ProfileId FROM PermissionSet WHERE IsOwnedByProfile = true AND Profile.UserType = 'Standard'
                           AND Profile.UserLicense.LicenseDefinitionKey = 'SFDC' AND Id NOT IN :withAccess LIMIT 1].ProfileId);
        System.runAs(me()) {
            PermissionSet ps = new PermissionSet(Name = 'Clone_Test_Accounts', Label = 'Clone Test Accounts');
            insert ps;
            insert new ObjectPermissions(ParentId = ps.Id, SobjectType = 'Account', PermissionsRead = true, PermissionsCreate = true, PermissionsEdit = true);
            insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id);
        }
        return u;
    }

    public static User me() {
        return [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
    }

    private static User userWith(Id profileId) {
        User u = new User(Alias = 'dclone', LastName = 'Clone Tester', Email = 'clone.tester@example.com', ProfileId = profileId,
            Username = 'clone.tester.' + EncodingUtil.convertToHex(Crypto.generateAesKey(128)).left(12) + '@example.com',
            TimeZoneSidKey = 'GMT', LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
        System.runAs(me()) { insert u; }
        return u;
    }
}
