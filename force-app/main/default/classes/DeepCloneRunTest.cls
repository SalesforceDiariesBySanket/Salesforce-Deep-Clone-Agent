/** What a run creates, and when it refuses to run. */
@isTest
private class DeepCloneRunTest {

    @TestSetup
    static void setup() {
        DeepCloneTestData.accountTree();
    }

    private static DeepClonePreview.Request plan() {
        return DeepCloneTestData.request([SELECT Id FROM Account WHERE Name = 'Clone Source'].Id);
    }

    private static Id cloneIt(DeepClonePreview.Request q) {
        Test.startTest();
        Id newId = DeepCloneTestData.cloneIt(q);
        Test.stopTest();
        return newId;
    }

    // ---- the copy ---------------------------------------------------------------------------

    @isTest
    static void shouldCopyFieldsAndRename_WhenPlanIsConfirmed() {
        DeepClonePreview.Request q = plan();
        q.setFields = 'Name={value} (Copy)';
        q.clearFields = 'Description';
        Account copy = [SELECT Name, Phone, Description FROM Account WHERE Id = :cloneIt(q)];
        Assert.areEqual('Clone Source (Copy)', copy.Name, 'The new name.');
        Assert.areEqual('555-0100', copy.Phone, 'A field nobody mentioned is copied.');
        Assert.isNull(copy.Description, 'A cleared field stays empty.');
    }

    @isTest
    static void shouldPointToTheCopies_WhenRecordsReferToEachOther() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts, Cases';
        Id newId = cloneIt(q);
        Contact worker = [SELECT ReportsTo.AccountId, Email FROM Contact WHERE AccountId = :newId AND LastName = 'Worker'];
        Assert.areEqual(newId, worker.ReportsTo.AccountId, 'The copied contact reports to the copied boss.');
        Assert.areEqual('bob@example.com', worker.Email, 'The email is copied.');
        Case child = [SELECT Parent.AccountId FROM Case WHERE AccountId = :newId AND Subject = 'Child case'];
        Assert.areEqual(newId, child.Parent.AccountId, 'The copied case hangs under the copied parent case.');
    }

    @isTest
    static void shouldMoveDatesAndSetStage_WhenAsked() {
        DeepClonePreview.Request q = plan();
        q.childFilters = 'Opportunities=IsWon = true';
        q.setFields = 'Opportunity.CloseDate=+10d;Opportunity.StageName=' + DeepCloneTestData.OPEN_STAGE;
        Opportunity copy = [SELECT CloseDate, IsWon, Amount FROM Opportunity WHERE AccountId = :cloneIt(q)];
        Assert.areEqual(Date.newInstance(2030, 3, 10), copy.CloseDate, 'Ten days after the original date.');
        Assert.isFalse(copy.IsWon, 'The stage was reset.');
        Assert.areEqual(200, copy.Amount, 'The amount is copied.');
    }

    @isTest
    static void shouldCopyBeyondOneTriggerBatch_WhenThereAreManyChildren() {
        DeepClonePreview.Request q = plan();
        List<SObject> contacts = new List<SObject>();
        for (Integer i = 0; i < 251; i++) { contacts.add(new Contact(LastName = 'Bulk ' + i, AccountId = q.sourceRecord)); }
        DeepCloneTestData.save(contacts);
        q.includeChildren = 'Contacts';
        Id newId = cloneIt(q);
        Assert.areEqual(253, [SELECT COUNT() FROM Contact WHERE AccountId = :newId], 'The 251 new contacts and the 2 from the setup.');
    }

    @isTest
    static void shouldMakeSeparateTrees_WhenSeveralCopiesAreAsked() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        q.copies = 3;
        q.setFields = 'Name=Clone Triple';
        cloneIt(q);
        List<Account> copies = [SELECT Id, (SELECT Id FROM Contacts) FROM Account WHERE Name = 'Clone Triple'];
        Assert.areEqual(3, copies.size(), 'Three accounts.');
        for (Account a : copies) { Assert.areEqual(2, a.Contacts.size(), 'Each copy has its own contacts.'); }
    }

    @isTest
    static void shouldCopyOnlyChildren_WhenThereIsATarget() {
        Account target = new Account(Name = 'Clone Target');
        DeepCloneTestData.save(new List<SObject>{ target });
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        q.targetParent = target.Id;
        Assert.isNull(cloneIt(q), 'The existing record is not a record this job made, so no new record is named.');
        Assert.areEqual(2, [SELECT COUNT() FROM Contact WHERE AccountId = :target.Id], 'Its new contacts.');
        Assert.areEqual(2, [SELECT COUNT() FROM Account], 'No new account.');
        Clone_Job__c job = [SELECT New_Root_Id__c, Result__c, Created_Ids__c FROM Clone_Job__c WITH SYSTEM_MODE];
        Assert.isNull(job.New_Root_Id__c, 'Nothing on the job points at the target as if it were new.');
        Assert.isTrue(job.Result__c.contains('NOT new'), job.Result__c);
        Assert.isFalse(job.Created_Ids__c.contains(String.valueOf(target.Id)), 'The target is not on the list of records the job made.');
    }

    @isTest
    static void shouldNameOnlyTheFirstCopies_WhenThereAreMany() {
        DeepClonePreview.Request q = plan();
        q.copies = 25;
        q.setFields = 'Name=Clone Many';
        cloneIt(q);
        String result = [SELECT Result__c FROM Clone_Job__c WITH SYSTEM_MODE].Result__c;
        Assert.areEqual(25, [SELECT COUNT() FROM Account WHERE Name = 'Clone Many'], 'All copies were made.');
        Assert.isTrue(result.contains('And 5 more new Account records.'), 'Twenty are named, the rest counted: ' + result);
        Assert.isTrue(result.contains('in Created Ids'), 'And the text says where every Id is: ' + result);
    }

    @isTest
    static void shouldStartAsDraft_WhenContractIsActivated() {
        DeepClonePreview.Request q = plan();
        DeepCloneTestData.contractWithOrder(q.sourceRecord);
        q.includeChildren = 'Contracts, Orders';
        Id newId = cloneIt(q);
        Contract copy = [SELECT Id, StatusCode FROM Contract WHERE AccountId = :newId];
        Assert.areEqual('Draft', copy.StatusCode, 'Salesforce does not allow a new activated contract.');
        Assert.areEqual(copy.Id, [SELECT ContractId FROM Order WHERE AccountId = :newId].ContractId, 'The order belongs to the copied contract.');
    }

    @isTest
    static void shouldNotTouchOriginalTasks_WhenACaseEmailIsCopied() {
        Case source = [SELECT Id FROM Case WHERE Subject = 'Parent case'];
        insert new EmailMessage(ParentId = source.Id, Subject = 'Hello', FromAddress = 'a@example.com', ToAddress = 'b@example.com', Status = '1', Incoming = true);
        DeepClonePreview.Request q = DeepCloneTestData.request(source.Id);
        q.includeChildren = 'EmailMessages, Tasks';
        Id newId = cloneIt(q);
        Assert.areEqual(1, [SELECT COUNT() FROM EmailMessage WHERE ParentId = :newId], 'The email is copied once.');
        Integer tasksBefore = [SELECT COUNT() FROM Task WHERE WhatId = :source.Id];
        delete [SELECT Id FROM Case WHERE Id = :newId];
        Assert.areEqual(tasksBefore, [SELECT COUNT() FROM Task WHERE WhatId = :source.Id], 'Deleting the copy leaves the original tasks alone.');
    }

    @isTest
    static void shouldNotCopyBlockedValues_WhenRulesAreActive() {
        DeepClonePlan.rulesForTest = new List<Clone_Rule__mdt>{
            new Clone_Rule__mdt(Object__c = 'Account', Field__c = 'Phone'), new Clone_Rule__mdt(Field__c = 'Email') };
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        Account copy = [SELECT Phone, (SELECT Email FROM Contacts) FROM Account WHERE Id = :cloneIt(q)];
        Assert.isNull(copy.Phone, 'Blocked on accounts.');
        for (Contact c : copy.Contacts) { Assert.isNull(c.Email, 'Blocked on every object.'); }
    }

    @isTest
    static void shouldGiveCopiesToTheUser_WhenTheOwnerIsInactive() {
        User former = DeepCloneTestData.standardUser();
        DeepClonePreview.Request q = plan();
        update new Account(Id = q.sourceRecord, OwnerId = former.Id);
        System.runAs(DeepCloneTestData.me()) { update new User(Id = former.Id, IsActive = false); }
        Assert.areEqual(UserInfo.getUserId(), [SELECT OwnerId FROM Account WHERE Id = :cloneIt(q)].OwnerId, 'An inactive user cannot own a new record.');
    }

    // ---- when nothing may be copied -----------------------------------------------------------

    private static DeepCloneRun.Response runAfter(DeepClonePreview.Response p, Integer minReadSeconds) {
        Test.startTest();
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, minReadSeconds);
        Test.stopTest();
        return r;
    }

    private static void assertNothingCopied(DeepCloneRun.Response r, String status) {
        Assert.areEqual(status, r.status, r.resultMessage);
        Assert.areEqual(1, [SELECT COUNT() FROM Account], 'No account was created.');
        Assert.areEqual(2, [SELECT COUNT() FROM Contact], 'No contact was created.');
    }

    @isTest
    static void shouldCopyOnce_WhenAJobRunsTwice() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        DeepCloneRun.Response first = DeepCloneTestData.run(p.jobNumber, 0);
        DeepCloneRun.Response second = runAfter(p, 0);
        Assert.areEqual(first.newRecordId, second.newRecordId, 'The second run reports the first result.');
        Assert.areEqual(2, [SELECT COUNT() FROM Account], 'The original and one copy.');
    }

    @isTest
    static void shouldRefuse_WhenThePlanWasShownSecondsAgo() {
        assertNothingCopied(runAfter(DeepCloneTestData.preview(plan()), 15), 'TooSoon');
    }

    @isTest
    static void shouldRefuse_WhenThePreviewIsOld() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        Test.setCreatedDate([SELECT Id FROM Clone_Job__c WITH SYSTEM_MODE].Id, Datetime.now().addHours(-2));
        assertNothingCopied(runAfter(p, 0), 'Expired');
    }

    @isTest
    static void shouldRefuse_WhenARecordWasAddedAfterThePreview() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Opportunities';
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        insert new Opportunity(Name = 'Late deal', AccountId = q.sourceRecord, StageName = DeepCloneTestData.OPEN_STAGE, CloseDate = Date.newInstance(2030, 1, 1));
        assertNothingCopied(runAfter(p, 0), 'Expired');
    }

    @isTest
    static void shouldNoticeAnEdit_WhenTheTimeOfChangeDiffers() {
        // A test cannot move LastModifiedDate of an existing record, so compare the two hashes directly.
        DeepClonePlan.Resolved before = new DeepClonePlan.Resolved();
        before.stamps.add('001000000000001AAA@1');
        DeepClonePlan.Resolved after = new DeepClonePlan.Resolved();
        after.stamps.add('001000000000001AAA@2');
        Assert.areNotEqual(DeepClonePlan.fingerprint(before), DeepClonePlan.fingerprint(after), 'An edit changes the fingerprint.');
    }

    @isTest
    static void shouldRefuse_WhenAdminRulesChangedAfterThePreview() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        DeepClonePlan.rulesForTest = new List<Clone_Rule__mdt>{ new Clone_Rule__mdt(Object__c = 'Account', Field__c = 'Phone') };
        assertNothingCopied(runAfter(p, 0), 'Expired');
    }

    @isTest
    static void shouldRefuse_WhenTheObjectLeftTheListAfterThePreview() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        DeepCloneTestData.settings(3, 'Case');
        DeepCloneRun.Response r = runAfter(p, 0);
        assertNothingCopied(r, 'Expired');
        Assert.isTrue(r.resultMessage.contains('An admin changed the Deep Clone settings'), r.resultMessage);
        Assert.areEqual('Draft', [SELECT Status__c FROM Clone_Job__c WITH SYSTEM_MODE].Status__c, 'The job was not started.');
    }

    @isTest
    static void shouldRefuse_WhenTheLevelLimitChangedAfterThePreview() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        DeepCloneTestData.levels(2);
        assertNothingCopied(runAfter(p, 0), 'Expired');
    }

    @isTest
    static void shouldRunTheSamePlan_WhenTheSettingsAreAsTheyWere() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        // Read again, not kept: the same values in a new record are the same settings.
        DeepCloneTestData.settings(3, DeepCloneTestData.OBJECTS);
        Assert.areEqual('Done', runAfter(p, 0).status, 'Nothing changed, so the plan runs.');
    }

    @isTest
    static void shouldReadOneJobNumber_HoweverItIsWritten() {
        Test.startTest();
        List<String> read = new List<String>{
            DeepCloneRun.normalise('7'), DeepCloneRun.normalise('clone-7'), DeepCloneRun.normalise(' CLONE-0007 '),
            DeepCloneRun.normalise('clone job CLONE-0007.'), DeepCloneRun.normalise('CLONE-12345') };
        String two = DeepCloneRun.normalise('CLONE-0012 (3 copies)');
        String count = DeepCloneRun.normalise('3 copies');
        String none = DeepCloneRun.normalise('the last one');
        Test.stopTest();
        Assert.areEqual(new List<String>{ 'CLONE-0007', 'CLONE-0007', 'CLONE-0007', 'CLONE-0007', 'CLONE-12345' }, read, 'A job number names one job.');
        Assert.areEqual('CLONE-0012 (3 copies)', two, 'Two numbers are never put together into the number of another job.');
        Assert.areEqual('3 copies', count, 'A number that counts something is not the number of a job.');
        Assert.areEqual('the last one', none, 'No number, no job.');
    }

    @isTest
    static void shouldNameNoJob_WhenTheTextHoldsMoreThanOneNumber() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        Assert.isTrue(p.ok, p.summary);
        String text = 'Batch 0, job ' + p.jobNumber;
        Test.startTest();
        DeepCloneRun.Response ran = DeepCloneTestData.run(text, 0);
        DeepCloneStatus.Response checked = DeepCloneTestData.check(text);
        DeepCloneTemplate.Response saved = DeepCloneTestData.saveTemplate(text, 'From two numbers', false);
        Test.stopTest();
        assertNothingCopied(ran, 'NotFound');
        Assert.areEqual('NotFound', checked.status, checked.resultMessage);
        Assert.isFalse(saved.ok, saved.message);
        Assert.areEqual('Draft', DeepCloneTestData.check(p.jobNumber).status, 'The draft is untouched.');
    }

    @isTest
    static void shouldStartNothing_WhenADraftIsAskedToContinue() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        Test.startTest();
        DeepCloneRun.Response r = DeepCloneTestData.continueJob(p.jobNumber);
        Test.stopTest();
        assertNothingCopied(r, 'Draft');
        Assert.isTrue(r.resultMessage.contains('was never started'), r.resultMessage);
        Assert.areEqual('Draft', DeepCloneTestData.check(p.jobNumber).status, 'Going on with a job never starts a plan.');
        Assert.areEqual('Done', DeepCloneTestData.run(p.jobNumber, 0).status, 'The plan still runs when it is confirmed.');
    }

    @isTest
    static void shouldContinueNothing_WhenTheJobIsFinished() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        DeepCloneRun.Response first = DeepCloneTestData.run(p.jobNumber, 0);
        Test.startTest();
        DeepCloneRun.Response r = DeepCloneTestData.continueJob(p.jobNumber);
        Test.stopTest();
        Assert.areEqual('Done', r.status, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('Nothing was continued'), r.resultMessage);
        Assert.areEqual(first.newRecordId, r.newRecordId, 'It reports the job as it is.');
        Assert.areEqual(2, [SELECT COUNT() FROM Account], 'The original and one copy.');
    }

    @isTest
    static void shouldRefuse_WhenTheJobDoesNotExist() {
        Test.startTest();
        DeepCloneRun.Response r = DeepCloneTestData.run('CLONE-999999', 0);
        Test.stopTest();
        assertNothingCopied(r, 'NotFound');
    }

    @isTest
    static void shouldRefuse_WhenTheJobBelongsToSomeoneElse() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        DeepCloneRun.Response r;
        System.runAs(DeepCloneTestData.standardUser()) { r = runAfter(p, 0); }
        assertNothingCopied(r, 'NotFound');
    }

    @isTest
    static void shouldSaveNothing_WhenOneRecordCannotBeSaved() {
        // The email passes the preview as text, but Salesforce refuses it when the contacts are saved.
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        q.setFields = 'Contact.Email=not-an-email';
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        Assert.isTrue(p.ok, p.summary);
        DeepCloneRun.Response r = runAfter(p, 0);
        assertNothingCopied(r, 'Failed');
        Assert.isTrue(r.resultMessage.contains('Email'), 'The reason names the field: ' + r.resultMessage);
        Assert.areEqual('Failed', DeepCloneTestData.run(p.jobNumber, 0).status, 'A failed job cannot run again.');
    }

    @isTest
    static void shouldSayHowManyWarningsWereLeftOut_WhenTheyDoNotFit() {
        DeepClonePlan.Resolved r = new DeepClonePlan.Resolved();
        r.rootObject = 'Account';
        r.targetParentId = [SELECT Id FROM Account WHERE Name = 'Clone Source'].Id;
        DeepCloneEngine.Result res = new DeepCloneEngine.Result();
        for (Integer i = 0; i < 400; i++) { res.warnings.add('Warning ' + i + ' ' + 'x'.repeat(100)); }
        Test.startTest();
        String text = DeepCloneRun.resultText('CLONE-0001', r, res);
        Test.stopTest();
        Assert.isTrue(text.length() <= 32768, 'The text fits in the field: ' + text.length());
        Assert.isTrue(text.contains('- Warning 0 '), 'The first warnings are there.');
        Assert.isFalse(text.contains('- Warning 399 '), 'The last ones did not fit.');
        Assert.isTrue(text.contains(' more warnings than fit in this text.'), 'It says so.');
        Assert.isTrue(text.endsWith('is on the clone job, in Created Ids.'), 'The closing lines are not cut off.');
    }

    @isTest
    static void shouldNameNoJob_WhenTheNumberCountsSomething() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        Assert.isTrue(p.ok, p.summary);
        // The digits of the draft's own number, as a count: "12 copies" for CLONE-0012.
        String text = Integer.valueOf(p.jobNumber.substringAfter('-')) + ' copies';
        Test.startTest();
        DeepCloneRun.Response ran = DeepCloneTestData.run(text, 0);
        DeepCloneStatus.Response checked = DeepCloneTestData.check(text);
        DeepCloneTemplate.Response saved = DeepCloneTestData.saveTemplate(text, 'From a count', false);
        Test.stopTest();
        assertNothingCopied(ran, 'NotFound');
        Assert.areEqual('NotFound', checked.status, checked.resultMessage);
        Assert.isFalse(saved.ok, saved.message);
        Assert.areEqual(0, [SELECT COUNT() FROM Clone_Template__c WITH SYSTEM_MODE], 'No template was saved.');
        Assert.areEqual('Draft', DeepCloneTestData.check(p.jobNumber).status, 'The draft is untouched.');
    }

    @isTest
    static void shouldDoNothing_WhenTheOperationIsNotKnown() {
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        Assert.isTrue(p.ok, p.summary);
        DeepCloneRun.Request q = new DeepCloneRun.Request();
        q.jobNumber = p.jobNumber;
        q.operation = 'resume';
        q.draftValidMinutes = 60;
        q.minReadSeconds = 0;
        Test.startTest();
        DeepCloneRun.Response r = DeepCloneRun.run(new List<DeepCloneRun.Request>{ q })[0];
        Test.stopTest();
        assertNothingCopied(r, 'Refused');
        Assert.isFalse(r.ok, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('"resume" is not known'), r.resultMessage);
        Assert.areEqual('Draft', DeepCloneTestData.check(p.jobNumber).status, 'An operation nobody knows does not start a plan.');
    }

    @isTest
    static void shouldFail_WhenARecordItMadeIsGone() {
        Account gone = new Account(Name = 'Clone Gone');
        DeepCloneTestData.save(new List<SObject>{ gone });
        Id sourceId = [SELECT Id FROM Account WHERE Name = 'Clone Source'].Id;
        delete gone;
        String refusal;
        Test.startTest();
        DeepCloneEngine.requireAll(new List<Id>{ sourceId });
        try {
            DeepCloneEngine.requireAll(new List<Id>{ sourceId, gone.Id });
        } catch (DeepCloneEngine.CloneException e) {
            refusal = e.getMessage();
        }
        Test.stopTest();
        Assert.isNotNull(refusal, 'A job does not say done when a record it lists does not exist.');
        Assert.isTrue(refusal.contains('1 of the 2 Account records this clone had made no longer exist'), refusal);
    }
}
