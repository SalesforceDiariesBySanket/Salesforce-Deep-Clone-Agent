/**
 * The Deep Clone Settings (hierarchy custom setting): which objects may be cloned and how many levels down.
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

    /** A request as the agent sends it: it names no object list and no level limit. */
    private static DeepClonePreview.Response preview(String includeChildren) {
        DeepClonePreview.Request q = new DeepClonePreview.Request();
        q.sourceRecord = sourceId();
        q.includeChildren = includeChildren;
        q.maxRecords = 500;
        return DeepCloneTestData.preview(q);
    }

    /** The values for the whole org. */
    private static void orgSettings(Integer levels, String objects) {
        insert as system new Deep_Clone_Settings__c(SetupOwnerId = UserInfo.getOrganizationId(), Max_Levels__c = levels, Allowed_Objects__c = objects);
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
    static void shouldRefuseEveryClone_WhenNothingIsSet() {
        Test.startTest();
        DeepClonePreview.Response r = preview(null);
        Test.stopTest();
        assertRefused(r, 'No object may be deep cloned yet');
        Assert.isTrue(r.summary.contains('An admin fills it in Setup, under Custom Settings, Deep Clone Settings.'), r.summary);
    }

    @isTest
    static void shouldRefuse_WhenTheLevelsAreNotSet() {
        orgSettings(null, 'Account');
        Test.startTest();
        DeepClonePreview.Response r = preview(null);
        Test.stopTest();
        assertRefused(r, 'How many levels one clone may copy is not set. An admin sets the number in Setup, under Custom Settings, Deep Clone Settings.');
    }

    @isTest
    static void shouldRefuse_WhenTheLevelsAreBelowOne() {
        orgSettings(0, 'Account');
        Test.startTest();
        DeepClonePreview.Response r = preview(null);
        Test.stopTest();
        assertRefused(r, 'How many levels one clone may copy is not set');
    }

    @isTest
    static void shouldRefuse_WhenTheObjectIsNotOnTheOrgsList() {
        orgSettings(3, 'Case, Opportunity');
        Test.startTest();
        DeepClonePreview.Response r = preview(null);
        Test.stopTest();
        assertRefused(r, 'Account is not on the list of objects that may be deep cloned (Case, Opportunity).');
    }

    @isTest
    static void shouldPlanUnderTheOrgsValues_WhenTheyAreSet() {
        orgSettings(1, ' Case, account ');
        Test.startTest();
        DeepClonePreview.Response r = preview('Contacts');
        Test.stopTest();
        Assert.isTrue(r.ok, 'Upper and lower case and spaces make no difference: ' + r.summary);
        DeepClonePlan.Request p = savedPlan();
        Assert.areEqual(1, p.maxDepth, 'The job keeps the level limit it was planned under.');
        Assert.areEqual('Case, account', p.allowedObjects, 'The job keeps the list it was planned under.');
    }

    @isTest
    static void shouldStopAtTheOrgsLevel_WhenAPathGoesDeeper() {
        orgSettings(1, 'Account');
        Test.startTest();
        DeepClonePreview.Response r = preview('Contacts, Contacts.Cases');
        Test.stopTest();
        assertRefused(r, 'One clone copies at most 1 levels');
    }

    @isTest
    static void shouldUseTheUsersOwnValues_WhenAnAdminGaveThemSome() {
        orgSettings(1, 'Case');
        User u = DeepCloneTestData.standardUser();
        // Only the list is the user's own. The level limit is left empty, so the org's number holds.
        insert as system new Deep_Clone_Settings__c(SetupOwnerId = u.Id, Allowed_Objects__c = 'Account');
        update new Account(Id = sourceId(), OwnerId = u.Id);

        DeepClonePreview.Response forUser;
        Test.startTest();
        System.runAs(u) { forUser = preview(null); }
        Test.stopTest();
        Assert.isTrue(forUser.ok, 'This user may clone accounts, and can read the settings without being an admin: ' + forUser.summary);
        DeepClonePlan.Request p = savedPlan();
        Assert.areEqual('Account', p.allowedObjects, 'The list of the user.');
        Assert.areEqual(1, p.maxDepth, 'The level limit of the org, because the user has none.');

        DeepClonePreview.Response forOthers = preview(null);
        Assert.isFalse(forOthers.ok, 'Everyone else is under the org list: ' + forOthers.summary);
        Assert.isTrue(forOthers.summary.contains('Account is not on the list of objects that may be deep cloned (Case).'), forOthers.summary);
    }

    @isTest
    static void shouldRefuseTheRun_WhenTheOrgsListChangedAfterThePreview() {
        orgSettings(3, 'Account');
        DeepClonePreview.Response p = preview(null);
        Assert.isTrue(p.ok, p.summary);
        Deep_Clone_Settings__c s = Deep_Clone_Settings__c.getOrgDefaults();
        s.Allowed_Objects__c = 'Case';
        update as system s;

        Test.startTest();
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, 0);
        Test.stopTest();
        Assert.areEqual('Expired', r.status, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('An admin changed the Deep Clone settings'), r.resultMessage);
        Assert.areEqual(1, [SELECT COUNT() FROM Account], 'No account was created.');
    }

    @isTest
    static void shouldRun_WhenTheSettingsAreUnchanged() {
        orgSettings(3, 'Account');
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
