/**
 * The Deep Clone Settings (hierarchy custom setting): how many levels down a clone looks, how many
 * records and related lists it may copy, and from how many records it runs in the background.
 * The other tests set their settings in memory. These read real setting records, as the agent's calls do.
 */
@isTest
private class DeepCloneSettingsTest {

    @TestSetup
    static void setup() {
        DeepCloneTestData.accountTree();
    }

    private static Id sourceId() {
        return [SELECT Id FROM Account WHERE Name = 'Clone Source'].Id;
    }

    /** A request as the agent sends it: it names no limit. */
    private static DeepClonePreview.Response preview(String includeChildren) {
        DeepClonePreview.Request q = new DeepClonePreview.Request();
        q.sourceRecord = sourceId();
        q.includeChildren = includeChildren;
        return DeepCloneTestData.preview(q);
    }

    /** The values for the whole org. The other three limits are wide enough not to matter. */
    private static void orgSettings(Integer levels) {
        insert as system new Deep_Clone_Settings__c(SetupOwnerId = UserInfo.getOrganizationId(), Max_Levels__c = levels,
            Max_Records__c = 500, Max_Lists__c = 25, Background_Above__c = 500);
    }

    private static void changeOrgSettings(Deep_Clone_Settings__c changes) {
        changes.Id = Deep_Clone_Settings__c.getOrgDefaults().Id;
        update as system changes;
    }

    private static DeepClonePlan.Request savedPlan() {
        return (DeepClonePlan.Request) JSON.deserialize([SELECT Plan__c FROM Clone_Job__c WITH SYSTEM_MODE].Plan__c, DeepClonePlan.Request.class);
    }

    private static void assertRefused(DeepClonePreview.Response r, String reason) {
        Assert.isFalse(r.ok, 'The plan should be refused: ' + r.summary);
        Assert.isTrue(r.summary.contains(reason), 'Expected "' + reason + '" in: ' + r.summary);
        Assert.areEqual(0, [SELECT COUNT() FROM Clone_Job__c WITH SYSTEM_MODE], 'A refused plan saves nothing.');
    }

    @isTest
    static void shouldNameEveryLimit_WhenNothingIsSet() {
        Test.startTest();
        DeepClonePreview.Response r = preview(null);
        Test.stopTest();
        assertRefused(r, 'How many levels one clone may copy is not set. An admin sets the number in Setup, under Custom Settings, Deep Clone Settings.');
        Assert.isTrue(r.summary.contains('How many records one clone may create is not set.'), r.summary);
        Assert.isTrue(r.summary.contains('How many related lists one clone may copy is not set.'), r.summary);
        Assert.isTrue(r.summary.contains('From how many records a clone runs in the background is not set.'), r.summary);
    }

    @isTest
    static void shouldNameOnlyTheLimitThatIsMissing_WhenTheOthersAreSet() {
        orgSettings(3);
        changeOrgSettings(new Deep_Clone_Settings__c(Max_Lists__c = null));
        Test.startTest();
        DeepClonePreview.Response r = preview(null);
        Test.stopTest();
        assertRefused(r, 'How many related lists one clone may copy is not set.');
        Assert.isFalse(r.summary.contains('How many levels') || r.summary.contains('How many records'), 'Only the missing one: ' + r.summary);
    }

    @isTest
    static void shouldRefuse_WhenTheLevelsAreBelowOne() {
        orgSettings(0);
        Test.startTest();
        DeepClonePreview.Response r = preview(null);
        Test.stopTest();
        assertRefused(r, 'How many levels one clone may copy is not set');
    }

    @isTest
    static void shouldCloneAnyObjectTheUserMayCreate_WhenNoRuleNamesIt() {
        orgSettings(3);
        Contact c = [SELECT Id FROM Contact WHERE LastName = 'Boss'];
        DeepClonePreview.Request q = new DeepClonePreview.Request();
        q.sourceRecord = c.Id;
        Test.startTest();
        DeepClonePreview.Response r = DeepCloneTestData.preview(q);
        Test.stopTest();
        Assert.isTrue(r.ok, 'There is no list of objects: a contact can be the record a clone starts from. ' + r.summary);
    }

    @isTest
    static void shouldRefuseAnObject_WhenACloneRuleNamesIt() {
        orgSettings(3);
        DeepClonePlan.rulesForTest = new List<Clone_Rule__mdt>{ new Clone_Rule__mdt(Object__c = 'Account') };
        Test.startTest();
        DeepClonePreview.Response r = preview(null);
        Test.stopTest();
        assertRefused(r, 'Account records are never copied: an admin rule.');
    }

    @isTest
    static void shouldRefuse_WhenTheRecordIsOneSalesforceKeepsItself() {
        orgSettings(3);
        ContentVersion file = new ContentVersion(Title = 'Note', PathOnClient = 'note.txt', VersionData = Blob.valueOf('x'));
        insert file;
        DeepClonePreview.Request q = new DeepClonePreview.Request();
        q.sourceRecord = file.Id;
        Test.startTest();
        DeepClonePreview.Response r = DeepCloneTestData.preview(q);
        Test.stopTest();
        assertRefused(r, 'ContentVersion records cannot be deep cloned: Salesforce keeps them itself.');
    }

    @isTest
    static void shouldPlanUnderTheOrgsValues_WhenTheyAreSet() {
        orgSettings(1);
        Test.startTest();
        DeepClonePreview.Response r = preview('Contacts');
        Test.stopTest();
        Assert.isTrue(r.ok, r.summary);
        DeepClonePlan.Request p = savedPlan();
        Assert.areEqual(1, p.maxDepth, 'The job keeps the level limit it was planned under.');
        Assert.areEqual(500, p.maxRecords, 'And the record limit.');
    }

    @isTest
    static void shouldUseTheUsersOwnValues_WhenAnAdminGaveThemSome() {
        orgSettings(1);
        User u = DeepCloneTestData.standardUser();
        // Only the level limit is the user's own. The other limits are left empty, so the org's numbers hold.
        insert as system new Deep_Clone_Settings__c(SetupOwnerId = u.Id, Max_Levels__c = 2);
        update new Account(Id = sourceId(), OwnerId = u.Id);

        Test.startTest();
        System.runAs(u) {
            DeepClonePreview.Response forUser = preview(null);
            Assert.isTrue(forUser.ok, 'A user reads the settings without being an admin: ' + forUser.summary);
        }
        Test.stopTest();
        DeepClonePlan.Request p = savedPlan();
        Assert.areEqual(2, p.maxDepth, 'The level limit of the user.');
        Assert.areEqual(500, p.maxRecords, 'The record limit of the org, because the user has none.');
    }

    @isTest
    static void shouldRefuse_WhenThePlanIsLargerThanTheOrgsRecordLimit() {
        orgSettings(3);
        changeOrgSettings(new Deep_Clone_Settings__c(Max_Records__c = 2));
        Test.startTest();
        DeepClonePreview.Response r = preview('Contacts');
        Test.stopTest();
        assertRefused(r, 'larger than the limit of 2 records for one clone. Narrow it with excludeChildren or childFilters. An admin can raise the limit in Setup, under Custom Settings, Deep Clone Settings.');
    }

    @isTest
    static void shouldNotGoAboveWhatTheBackgroundCanCopy_WhenTheRecordLimitIsSetHigher() {
        orgSettings(3);
        changeOrgSettings(new Deep_Clone_Settings__c(Max_Records__c = 9999));
        Test.startTest();
        DeepClonePreview.Response r = preview(null);
        Test.stopTest();
        Assert.isTrue(r.ok, r.summary);
        Assert.areEqual(DeepCloneBackground.MAX_RECORDS, savedPlan().maxRecords, 'The plan keeps the limit that holds.');
    }

    @isTest
    static void shouldRefuse_WhenThePlanHasMoreListsThanTheOrgAllows() {
        orgSettings(3);
        changeOrgSettings(new Deep_Clone_Settings__c(Max_Lists__c = 1));
        Test.startTest();
        DeepClonePreview.Response r = preview('Contacts, Cases');
        Test.stopTest();
        assertRefused(r, 'This plan covers more than 1 related lists, the limit for one clone.');
    }

    @isTest
    static void shouldPlanForTheBackground_WhenThePlanIsAboveTheOrgsNumber() {
        orgSettings(3);
        changeOrgSettings(new Deep_Clone_Settings__c(Background_Above__c = 0));
        Test.startTest();
        DeepClonePreview.Response r = preview('Contacts');
        Test.stopTest();
        Assert.isTrue(r.ok, r.summary);
        Assert.isTrue(r.summary.containsIgnoreCase('background'), 'The plan says it runs in the background: ' + r.summary);
        Assert.areEqual(0, savedPlan().backgroundAbove, 'The job keeps the number it was planned under.');
    }

    @isTest
    static void shouldRefuseTheRun_WhenALimitChangedAfterThePreview() {
        orgSettings(3);
        DeepClonePreview.Response p = preview(null);
        Assert.isTrue(p.ok, p.summary);
        changeOrgSettings(new Deep_Clone_Settings__c(Max_Records__c = 400));

        Test.startTest();
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, 0);
        Test.stopTest();
        Assert.areEqual('Expired', r.status, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('An admin changed the Deep Clone settings'), r.resultMessage);
        Assert.areEqual(1, [SELECT COUNT() FROM Account], 'No account was created.');
    }

    @isTest
    static void shouldStopAtTheOrgsLevel_WhenAPathGoesDeeper() {
        orgSettings(1);
        Test.startTest();
        DeepClonePreview.Response r = preview('Contacts, Contacts.Cases');
        Test.stopTest();
        assertRefused(r, 'One clone copies at most 1 levels');
    }

    @isTest
    static void shouldRun_WhenTheSettingsAreUnchanged() {
        orgSettings(3);
        DeepClonePreview.Response p = preview('Contacts');
        Assert.isTrue(p.ok, p.summary);
        Test.startTest();
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, 0);
        Test.stopTest();
        Assert.areEqual('Done', r.status, r.resultMessage);
        Assert.areEqual(2, [SELECT COUNT() FROM Account], 'The copy exists.');
        Assert.areEqual(4, [SELECT COUNT() FROM Contact], 'With its two contacts.');
    }
}
