/** Looking at a job: it says what the job is, and changes nothing. */
@isTest
private class DeepCloneStatusTest {

    @TestSetup
    static void setup() {
        DeepCloneTestData.accountTree();
    }

    private static DeepClonePreview.Request plan() {
        DeepClonePreview.Request q = DeepCloneTestData.request([SELECT Id FROM Account WHERE Name = 'Clone Source'].Id);
        q.includeChildren = 'Contacts';
        return q;
    }

    private static DeepCloneStatus.Response check(String jobNumber) {
        Test.startTest();
        DeepCloneStatus.Response r = DeepCloneTestData.check(jobNumber);
        Test.stopTest();
        return r;
    }

    @isTest
    static void shouldCopyNothing_WhenADraftIsAskedAbout() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        // Minutes after the preview a run would copy. A look must not.
        Test.setCreatedDate([SELECT Id FROM Clone_Job__c WITH SYSTEM_MODE].Id, Datetime.now().addMinutes(-5));
        DeepCloneStatus.Response r = check(p.jobNumber);
        Assert.areEqual('Draft', r.status, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('has NOT been run'), r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('Contacts (Contact): 2 [requested]'), 'The plan can be shown again: ' + r.resultMessage);
        Assert.areEqual(1, [SELECT COUNT() FROM Account], 'No account was created.');
        Assert.areEqual(2, [SELECT COUNT() FROM Contact], 'No contact was created.');
        Assert.areEqual('Draft', [SELECT Status__c FROM Clone_Job__c WITH SYSTEM_MODE].Status__c, 'The job is as it was.');
        Assert.areEqual(0, [SELECT COUNT() FROM AsyncApexJob WHERE ApexClass.Name = 'DeepCloneBackground'], 'Nothing was started.');
    }

    @isTest
    static void shouldGiveTheResult_WhenTheJobIsDone() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        DeepCloneRun.Response ran = DeepCloneTestData.run(p.jobNumber, 0);
        DeepCloneStatus.Response r = check(p.jobNumber);
        Assert.areEqual('Done', r.status, r.resultMessage);
        Assert.areEqual(ran.newRecordId, r.newRecordId, 'The same new record as the run reported.');
        Assert.isTrue(r.resultMessage.contains('3 records were created'), r.resultMessage);
        Assert.areEqual(2, [SELECT COUNT() FROM Account], 'Looking copies nothing more.');
    }

    @isTest
    static void shouldSayNothingIsLeft_WhenTheRunFailed() {
        DeepClonePreview.Request q = plan();
        q.setFields = 'Contact.Email=not-an-email';
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        DeepCloneTestData.run(p.jobNumber, 0);
        DeepCloneStatus.Response r = check(p.jobNumber);
        Assert.areEqual('Failed', r.status, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('left nothing behind'), r.resultMessage);
        Assert.areEqual('', r.newRecordId, 'There is no new record.');
    }

    @isTest
    static void shouldFindNothing_WhenTheJobBelongsToSomeoneElse() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        DeepCloneStatus.Response r;
        System.runAs(DeepCloneTestData.standardUser()) { r = check(p.jobNumber); }
        Assert.areEqual('NotFound', r.status, r.resultMessage);
    }

    @isTest
    static void shouldListTheLatestJobs_WhenNoNumberIsGiven() {
        DeepClonePreview.Response first = DeepCloneTestData.preview(plan());
        DeepClonePreview.Response second = DeepCloneTestData.preview(plan());
        DeepCloneTestData.run(second.jobNumber, 0);
        DeepCloneStatus.Response r = check(null);
        Assert.areEqual('List', r.status, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains(first.jobNumber + ': Draft, Account "Clone Source", 3 records'), r.resultMessage);
        Assert.isTrue(r.resultMessage.contains(second.jobNumber + ': Done'), r.resultMessage);
    }

    @isTest
    static void shouldSayThereAreNone_WhenTheUserHasNoJobs() {
        DeepCloneStatus.Response r = check('');
        Assert.areEqual('List', r.status, r.resultMessage);
        Assert.areEqual('You have no clone jobs.', r.resultMessage, 'Nothing to list.');
    }
}
