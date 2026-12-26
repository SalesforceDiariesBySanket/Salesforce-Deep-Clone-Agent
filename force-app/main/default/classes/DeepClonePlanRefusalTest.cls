/** Requests that cannot be done safely are refused before anything is saved, with the reason. */
@isTest
private class DeepClonePlanRefusalTest {

    @TestSetup
    static void setup() {
        DeepCloneTestData.accountTree();
    }

    private static Id sourceId() {
        return [SELECT Id FROM Account WHERE Name = 'Clone Source'].Id;
    }

    private static DeepClonePreview.Request plan() {
        return DeepCloneTestData.request(sourceId());
    }

    private static DeepClonePreview.Response preview(DeepClonePreview.Request q) {
        Test.startTest();
        DeepClonePreview.Response r = DeepCloneTestData.preview(q);
        Test.stopTest();
        return r;
    }

    private static void assertRefused(DeepClonePreview.Request q, String reason) {
        DeepClonePreview.Response r = preview(q);
        Assert.isFalse(r.ok, 'The plan should be refused: ' + r.summary);
        Assert.areEqual('', r.jobNumber, 'A refused plan has no job.');
        Assert.isTrue(r.summary.contains(reason), 'Expected "' + reason + '" in: ' + r.summary);
        Assert.areEqual(0, [SELECT COUNT() FROM Clone_Job__c WITH SYSTEM_MODE], 'A refused plan saves nothing.');
    }

    private static Id deletedAccount() {
        Account gone = new Account(Name = 'Clone Gone');
        DeepCloneTestData.save(new List<SObject>{ gone });
        delete gone;
        return gone.Id;
    }

    @isTest
    static void shouldRefuse_WhenTargetWasDeleted() {
        DeepClonePreview.Request q = plan();
        q.targetParent = deletedAccount();
        assertRefused(q, 'Target record');
    }

    @isTest
    static void shouldRefuse_WhenThePlanHasMoreListsThanAllowed() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts, Opportunities, Cases';
        q.maxLists = 2;
        assertRefused(q, 'This plan covers more than 2 related lists, the limit for one clone. Leave some out');
    }

    @isTest
    static void shouldRefuse_WhenTargetIsNotAnId() {
        DeepClonePreview.Request q = plan();
        q.targetParent = 'the other account';
        assertRefused(q, 'No record Id found in targetParent');
    }

    @isTest
    static void shouldRefuse_WhenFilterNamesAnUnknownList() {
        DeepClonePreview.Request q = plan();
        q.childFilters = 'Spaceships=Name = \'x\'';
        assertRefused(q, 'childFilters names "spaceships"');
    }

    @isTest
    static void shouldRefuse_WhenTheUserAsksForAListWithoutAccess() {
        User u = DeepCloneTestData.accountOnlyUser();
        update new Account(Id = sourceId(), OwnerId = u.Id);
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        DeepClonePreview.Response r;
        System.runAs(u) { r = preview(q); }
        Assert.isFalse(r.ok, r.summary);
        Assert.isTrue(r.summary.contains('or you do not have access to it'), r.summary);
    }

    @isTest
    static void shouldRefuse_WhenSourceIsNotAnId() {
        DeepClonePreview.Request q = plan();
        q.sourceRecord = 'the big account';
        assertRefused(q, 'No record Id found');
    }

    @isTest
    static void shouldRefuse_WhenObjectIsNotAllowed() {
        DeepClonePreview.Request q = plan();
        DeepCloneTestData.settings(3, 'Case');
        assertRefused(q, 'Account is not on the list of objects that may be deep cloned (Case). An admin adds objects to that list in Setup, under Custom Settings, Deep Clone Settings.');
    }

    @isTest
    static void shouldRefuse_WhenRecordWasDeleted() {
        assertRefused(DeepCloneTestData.request(deletedAccount()), 'was not found');
    }

    @isTest
    static void shouldRefuse_WhenThereAreTooManyRecords() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        q.maxRecords = 2;
        assertRefused(q, 'larger than the limit of 2 records');
    }

    @isTest
    static void shouldRefuse_WhenCopiesIsNotAWholeNumber() {
        DeepClonePreview.Request q = plan();
        q.copies = 1.5;
        assertRefused(q, 'copies must be a whole number');
    }

    @isTest
    static void shouldRefuse_WhenListNameIsUnknown() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contactz';
        assertRefused(q, 'is not a child relationship path');
    }

    @isTest
    static void shouldRefuse_WhenPathIsTooDeep() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts, Contacts.Cases';
        DeepCloneTestData.levels(1);
        assertRefused(q, 'One clone copies at most 1 levels');
    }

    @isTest
    static void shouldRefuse_WhenParentListIsMissing() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts.Cases';
        assertRefused(q, 'is not being copied');
    }

    @isTest
    static void shouldRefuse_WhenListIsBothIncludedAndExcluded() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        q.excludeChildren = 'Contacts';
        assertRefused(q, 'in both includeChildren and excludeChildren');
    }

    @isTest
    static void shouldRefuse_WhenFilterIsNotValid() {
        DeepClonePreview.Request q = plan();
        q.childFilters = 'Contacts=Nonsense = 1';
        assertRefused(q, 'The filter for Contacts is not valid');
    }

    @isTest
    static void shouldRefuse_WhenTargetIsTheSource() {
        DeepClonePreview.Request q = plan();
        q.targetParent = q.sourceRecord;
        assertRefused(q, 'is the source record itself');
    }

    @isTest
    static void shouldRefuse_WhenTargetIsAnotherObject() {
        DeepClonePreview.Request q = plan();
        q.targetParent = [SELECT Id FROM Contact LIMIT 1].Id;
        assertRefused(q, 'must be a Account record');
    }

    @isTest
    static void shouldRefuse_WhenRequiredFieldIsCleared() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Opportunities';
        q.clearFields = 'Opportunity.CloseDate';
        assertRefused(q, 'is required, so it cannot be left out');
    }

    @isTest
    static void shouldRefuse_WhenDateIsImpossible() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Opportunities';
        q.setFields = 'Opportunity.CloseDate=2026-13-45';
        assertRefused(q, 'cannot be used for Opportunity > CloseDate');
    }

    @isTest
    static void shouldRefuse_WhenValueIsAPlaceholder() {
        DeepClonePreview.Request q = plan();
        q.setFields = 'Description={Phone}';
        assertRefused(q, 'Description');
    }

    @isTest
    static void shouldRefuse_WhenParentLinkIsSet() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        q.setFields = 'Contact.AccountId=' + q.sourceRecord;
        assertRefused(q, 'links the copy to its new parent');
    }
}
