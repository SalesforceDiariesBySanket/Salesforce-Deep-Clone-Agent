/** Copies in parts. Apex tests do not run a chain of jobs, so the tests run the parts themselves. */
@isTest
private class DeepCloneBackgroundTest {

    @TestSetup
    static void setup() {
        DeepCloneTestData.accountTree();
    }

    private static DeepClonePreview.Request plan() {
        DeepClonePreview.Request q = DeepCloneTestData.request([SELECT Id FROM Account WHERE Name = 'Clone Source'].Id);
        q.includeChildren = 'Contacts, Cases';
        q.setFields = 'Name=Clone Copy';
        q.backgroundAbove = 0;
        return q;
    }

    /** Starts the plan. The first part, the record itself, runs at stopTest. */
    private static Clone_Job__c start(DeepClonePreview.Request q) {
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        Assert.isTrue(p.ok, p.summary);
        Test.startTest();
        DeepCloneRun.Response r = DeepCloneTestData.run(p.jobNumber, 0);
        Assert.areEqual('Running', r.status, r.resultMessage);
        Assert.isFalse(r.ok, 'Nothing is complete yet.');
        Test.stopTest();
        return job();
    }

    private static Clone_Job__c job() {
        return [SELECT Id, Name, Status__c, Result__c, Error__c, Created_Ids__c, Work__c, New_Root_Id__c, Record_Count__c, LastModifiedDate FROM Clone_Job__c WITH SYSTEM_MODE];
    }

    private static Clone_Job__c runToTheEnd(Id jobId, Integer part) {
        for (Integer i = 0; i < 30 && job().Work__c != null; i++) {
            DeepClonePlan.infoCache.clear();   // a real part starts in a transaction of its own
            DeepCloneBackground.doPart(jobId, part);
        }
        return job();
    }

    private static void assertNothingLeft(Clone_Job__c job) {
        Assert.areEqual('Failed', job.Status__c, '' + job.Error__c);
        Assert.isTrue(job.Error__c.contains('were deleted again'), '' + job.Error__c);
        Assert.isNull(job.Created_Ids__c, 'No record is left.');
        Assert.areEqual(1, [SELECT COUNT() FROM Account], 'Only the source account.');
        Assert.areEqual(2, [SELECT COUNT() FROM Contact], 'Only the source contacts.');
    }

    // ---- copy -------------------------------------------------------------------------------

    @isTest
    static void shouldSayItRunsInTheBackground_WhenThePlanIsLarge() {
        Test.startTest();
        DeepClonePreview.Response p = DeepCloneTestData.preview(plan());
        Test.stopTest();
        Assert.isTrue(p.summary.contains('How it runs: in the background'), p.summary);
    }

    @isTest
    static void shouldCopyTheWholeTree_WhenRunInParts() {
        Clone_Job__c done = runToTheEnd(start(plan()).Id, 2);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Assert.areEqual(5, done.Record_Count__c, 'One account, two contacts, two cases.');
        Assert.isTrue(done.Result__c.contains('Clone Copy'), done.Result__c);
        Account copy = [SELECT Phone, (SELECT Email FROM Contacts ORDER BY Email), (SELECT Id FROM Cases) FROM Account WHERE Id = :done.New_Root_Id__c];
        Assert.areEqual('555-0100', copy.Phone, 'Fields are copied.');
        Assert.areEqual('ann@example.com', copy.Contacts[0].Email, 'Fields of the children are copied.');
        Assert.areEqual(2, copy.Cases.size(), 'The cases are under the copy.');
    }

    @isTest
    static void shouldLinkCopies_WhenARecordPointsAtALaterOne() {
        Contact boss = [SELECT Id FROM Contact WHERE LastName = 'Boss'];
        Contact worker = [SELECT Id FROM Contact WHERE LastName = 'Worker'];
        update new Contact(Id = worker.Id, ReportsToId = null);
        update new Contact(Id = boss.Id, ReportsToId = worker.Id);
        Clone_Job__c done = runToTheEnd(start(plan()).Id, 1);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Contact copy = [SELECT ReportsTo.AccountId, ReportsTo.LastName FROM Contact WHERE AccountId = :done.New_Root_Id__c AND LastName = 'Boss'];
        Assert.areEqual('Worker', copy.ReportsTo.LastName, 'The link is copied.');
        Assert.areEqual(done.New_Root_Id__c, copy.ReportsTo.AccountId, 'It points at the copy, not at the original.');
    }

    @isTest
    static void shouldKeepTreesApart_WhenSeveralCopiesAreMade() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        q.copies = 3;
        Clone_Job__c done = runToTheEnd(start(q).Id, 4);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        List<Account> copies = [SELECT Id, (SELECT ReportsTo.AccountId FROM Contacts WHERE LastName = 'Worker') FROM Account WHERE Name = 'Clone Copy'];
        Assert.areEqual(3, copies.size(), 'Three accounts.');
        for (Account a : copies) { Assert.areEqual(a.Id, a.Contacts[0].ReportsTo.AccountId, 'Each contact reports to the boss in its own tree.'); }
    }

    @isTest
    static void shouldFillTheTarget_WhenChildrenAreCopiedIntoARecord() {
        Account target = new Account(Name = 'Clone Target');
        DeepCloneTestData.save(new List<SObject>{ target });
        DeepClonePreview.Request q = plan();
        q.setFields = null;
        q.targetParent = target.Id;
        Clone_Job__c done = runToTheEnd(start(q).Id, 200);
        Assert.areEqual(target.Id, done.New_Root_Id__c, '' + done.Error__c);
        Assert.areEqual(2, [SELECT COUNT() FROM Contact WHERE AccountId = :target.Id], 'The contacts were copied into it.');
        Assert.areEqual(2, [SELECT COUNT() FROM Account], 'No new account.');
    }

    @isTest
    static void shouldRunInTheBackground_WhenTheUserChoseIt() {
        DeepClonePreview.Request q = plan();
        q.backgroundAbove = 500;
        DeepClonePreview.Response p = DeepCloneTestData.preview(q);
        DeepCloneRun.Request run = new DeepCloneRun.Request();
        run.jobNumber = p.jobNumber;
        run.draftValidMinutes = 60;
        run.minReadSeconds = 0;
        run.inBackground = true;
        Test.startTest();
        String status = DeepCloneRun.run(new List<DeepCloneRun.Request>{ run })[0].status;
        Test.stopTest();
        Assert.areEqual('Running', status, 'A small plan runs in the background on request.');
    }

    /** A source an ordinary user owns, so that the test does not depend on the sharing of the org. */
    private static DeepClonePreview.Request ownedBy(User u) {
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        update new Account(Id = q.sourceRecord, OwnerId = u.Id);
        List<Contact> contacts = [SELECT Id FROM Contact];
        for (Contact c : contacts) { c.OwnerId = u.Id; }
        update contacts;
        return q;
    }

    @isTest
    static void shouldCopyAsTheUser_WhenTheUserIsNoAdmin() {
        User u = DeepCloneTestData.standardUser();
        DeepClonePreview.Request q = ownedBy(u);
        Clone_Job__c done;
        System.runAs(u) { done = runToTheEnd(start(q).Id, 200); }
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Assert.areEqual(u.Id, [SELECT CreatedById FROM Account WHERE Id = :done.New_Root_Id__c].CreatedById, 'The copy is made by the user who asked.');
        Assert.areEqual(2, [SELECT COUNT() FROM Contact WHERE AccountId = :done.New_Root_Id__c], 'With both contacts.');
    }

    @isTest
    static void shouldDeleteWhatItMade_WhenTheUserIsNoAdmin() {
        User u = DeepCloneTestData.standardUser();
        DeepClonePreview.Request q = ownedBy(u);
        q.setFields = 'Contact.Email=not-an-email';
        Clone_Job__c failed;
        System.runAs(u) { failed = runToTheEnd(start(q).Id, 200); }
        assertNothingLeft(failed);
    }

    // ---- warnings ---------------------------------------------------------------------------

    @isTest
    static void shouldWarn_WhenASourceIsEditedWhileRunning() {
        Clone_Job__c running = start(plan());
        DeepCloneBackground.Work w = (DeepCloneBackground.Work) JSON.deserialize(running.Work__c, DeepCloneBackground.Work.class);
        w.startedAt = Datetime.now().addDays(-1);   // every source record is now newer than the start
        update as system new Clone_Job__c(Id = running.Id, Work__c = JSON.serialize(w));
        Clone_Job__c done = runToTheEnd(running.Id, 200);
        Assert.isTrue(done.Result__c.contains('Contact source records were edited while the clone was running'), done.Result__c);
    }

    @isTest
    static void shouldWarn_WhenSalesforceFillsABlockedValueAgain() {
        // A case takes its account from its contact.
        DeepClonePlan.rulesForTest = new List<Clone_Rule__mdt>{ new Clone_Rule__mdt(Object__c = 'Case', Field__c = 'AccountId') };
        Case source = [SELECT Id FROM Case WHERE Subject = 'Parent case'];
        update new Case(Id = source.Id, ContactId = [SELECT Id FROM Contact WHERE LastName = 'Boss'].Id);
        DeepClonePreview.Request q = DeepCloneTestData.request(source.Id);
        q.backgroundAbove = 0;
        Clone_Job__c done = runToTheEnd(start(q).Id, 200);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Assert.isTrue(done.Result__c.contains('Case > AccountId'), done.Result__c);
    }

    // ---- failures ---------------------------------------------------------------------------

    @isTest
    static void shouldDeleteWhatItMade_WhenAPartFails() {
        DeepClonePreview.Request q = plan();
        q.setFields = 'Contact.Email=not-an-email';
        Clone_Job__c running = start(q);
        Assert.areEqual(2, [SELECT COUNT() FROM Account], 'The account was made by the first part.');
        Clone_Job__c failed = runToTheEnd(running.Id, 200);
        assertNothingLeft(failed);
        Assert.isTrue(failed.Error__c.contains('Email'), 'The reason names the field: ' + failed.Error__c);
    }

    @isTest
    static void shouldDeleteWhatItMade_WhenASourceDisappears() {
        Clone_Job__c running = start(plan());
        delete [SELECT Id FROM Case WHERE Subject = 'Child case'];
        Clone_Job__c failed = runToTheEnd(running.Id, 200);
        assertNothingLeft(failed);
        Assert.isTrue(failed.Error__c.contains('while the clone was running'), failed.Error__c);
    }

    @isTest
    static void shouldDeleteWhatItMade_WhenRecordsHoldEachOther() {
        // Cases are copied before contacts. Once they are linked, the contacts can only be deleted after the cases.
        update new Case(Id = [SELECT Id FROM Case WHERE Subject = 'Parent case'].Id, ContactId = [SELECT Id FROM Contact WHERE LastName = 'Boss'].Id);
        Clone_Job__c running = start(plan());
        for (Integer i = 0; i < 3; i++) { DeepCloneBackground.doPart(running.Id, 200); }   // cases, contacts, links
        Assert.areEqual(2, [SELECT COUNT() FROM Case WHERE Contact.LastName = 'Boss'], 'The copied case is linked to the copied contact.');
        new DeepCloneBackground(running.Id, 200, 3).afterPart('Something unexpected');
        assertNothingLeft(runToTheEnd(running.Id, 200));
        Assert.areEqual(2, [SELECT COUNT() FROM Case], 'Only the source cases.');
    }

    @isTest
    static void shouldTrySmallerParts_WhenALimitIsBroken() {
        Clone_Job__c running = start(plan());
        String error = 'System.LimitException: Too many SOQL queries: 201';
        Assert.areEqual(50, new DeepCloneBackground(running.Id, 200, 0).afterPart(error).part, 'A quarter of the part.');
        Assert.areEqual('Running', job().Status__c, 'The job goes on.');
        new DeepCloneBackground(running.Id, 1, 0).afterPart(error);
        Assert.areEqual('Undoing', job().Status__c, 'One record alone breaks the limit: give up.');
        assertNothingLeft(runToTheEnd(running.Id, 200));
    }

    @isTest
    static void shouldTryAgainThreeTimes_WhenARecordIsLocked() {
        Clone_Job__c running = start(plan());
        String error = 'UNABLE_TO_LOCK_ROW: unable to obtain exclusive access to this record';
        Assert.areEqual(3, new DeepCloneBackground(running.Id, 200, 2).afterPart(error).tries, 'It waits and tries again.');
        new DeepCloneBackground(running.Id, 200, 3).afterPart(error);
        Assert.areEqual('Undoing', job().Status__c, 'After three tries it gives up.');
    }

    @isTest
    static void shouldKeepTheIds_WhenTheUndoFailsToo() {
        Clone_Job__c running = start(plan());
        String error = 'System.LimitException: Too many SOQL queries: 201';
        new DeepCloneBackground(running.Id, 1, 0).afterPart(error);
        Assert.isNull(new DeepCloneBackground(running.Id, 1, 0).afterPart(error), 'Nothing more is started.');
        Clone_Job__c failed = job();
        Assert.areEqual('Failed', failed.Status__c, 'The job is closed.');
        Assert.areEqual([SELECT Id FROM Account WHERE Name = 'Clone Copy'].Id, (Id) failed.Created_Ids__c, 'The job says what is left.');
        Assert.isTrue(failed.Error__c.contains('1 records it had made could not be deleted'), failed.Error__c);
    }

    // ---- asking for a running job -----------------------------------------------------------

    @isTest
    static void shouldShowProgress_WhenARunningJobIsAskedFor() {
        Clone_Job__c running = start(plan());
        DeepCloneRun.Response r = DeepCloneTestData.run(running.Name, 0);
        Assert.areEqual('Running', r.status, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('1 of 5 records so far'), r.resultMessage);
        Assert.areEqual(2, [SELECT COUNT() FROM Account], 'Asking copies nothing.');
    }

    @isTest
    static void shouldStartAgain_WhenTheChainHasStopped() {
        Clone_Job__c running = start(plan());
        Clone_Job__c quiet = (Clone_Job__c) JSON.deserialize('{"Id":"' + running.Id + '","LastModifiedDate":"2020-01-01T00:00:00.000Z"}', Clone_Job__c.class);
        Assert.isTrue(DeepCloneBackground.resumeIfStuck(quiet), 'No sign of life for years.');
        Assert.isFalse(DeepCloneBackground.resumeIfStuck(running), 'A job that just moved is left alone.');
    }
}
