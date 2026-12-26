/** Copies in parts. Apex tests do not run a chain of jobs, so the tests run the parts themselves. */
@isTest
private class DeepCloneBackgroundTest {

    private static final String LIMIT_ERROR = 'System.LimitException: Too many SOQL queries: 201';

    @TestSetup
    static void setup() {
        DeepCloneTestData.accountTree();
    }

    private static DeepClonePreview.Request plan() {
        DeepClonePreview.Request q = DeepCloneTestData.request([SELECT Id FROM Account WHERE Name = 'Clone Source'].Id);
        q.includeChildren = 'Contacts, Cases';
        q.setFields = 'Name=Clone Copy';
        DeepCloneTestData.backgroundAbove(0);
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
        return [SELECT Id, Name, Status__c, Stopped__c, Chain__c, Result__c, Error__c, Created_Ids__c, Work__c, New_Root_Id__c, Record_Count__c
                FROM Clone_Job__c WITH SYSTEM_MODE ORDER BY Name LIMIT 1];
    }

    /** A part of the chain that works on the job now. */
    private static DeepCloneBackground worker(Integer part, String scope) {
        Clone_Job__c j = job();
        DeepClonePlan.infoCache.clear();   // a real part starts in a transaction of its own
        return new DeepCloneBackground(j.Id, j.Chain__c, part, scope);
    }

    private static Clone_Job__c runToTheEnd(Integer part) {
        DeepCloneBackground.fullPart = part;
        for (Integer i = 0; i < 30 && job().Work__c != null; i++) { worker(part, null).doPart(); }
        return job();
    }

    private static Integer made() {
        return job().Created_Ids__c.split(',').size();
    }

    private static void assertNothingLeft(Clone_Job__c job) {
        Assert.areEqual('Failed', job.Status__c, '' + job.Error__c);
        Assert.isTrue(job.Error__c.contains('were deleted again'), '' + job.Error__c);
        Assert.isNull(job.Created_Ids__c, 'No record is left.');
        Assert.areEqual(1, [SELECT COUNT() FROM Account WHERE Name LIKE 'Clone%'], 'Only the source account.');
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
        start(plan());
        Clone_Job__c done = runToTheEnd(1);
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
        start(plan());
        Clone_Job__c done = runToTheEnd(1);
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
        start(q);
        Clone_Job__c done = runToTheEnd(4);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        List<Account> copies = [SELECT Id, (SELECT ReportsTo.AccountId FROM Contacts WHERE LastName = 'Worker') FROM Account WHERE Name = 'Clone Copy'];
        Assert.areEqual(3, copies.size(), 'Three accounts.');
        for (Account a : copies) { Assert.areEqual(a.Id, a.Contacts[0].ReportsTo.AccountId, 'Each contact reports to the boss in its own tree.'); }
    }

    @isTest
    static void shouldLinkAtOnce_WhenBothRecordsAreInOnePart() {
        Account elsewhere = new Account(Name = 'Other employer');
        DeepCloneTestData.save(new List<SObject>{ elsewhere });
        Contact outside = new Contact(LastName = 'Other manager', AccountId = elsewhere.Id);
        DeepCloneTestData.save(new List<SObject>{ outside });
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        q.excludeChildren = 'all';
        start(q);
        worker(200, null).doPart();
        Assert.areEqual(3, made(), 'Both contacts were made in one part.');
        Contact copy = [SELECT ReportsTo.LastName, ReportsTo.AccountId, AccountId FROM Contact WHERE LastName = 'Worker' AND Account.Name = 'Clone Copy'];
        Assert.areEqual('Boss', copy.ReportsTo.LastName, 'The link is set in the same part, from the same read as the other fields.');
        Assert.areEqual(copy.AccountId, copy.ReportsTo.AccountId, 'And it points at the copy.');

        // The source gets another manager before the job ends. The copy keeps what its source had when it was copied.
        update new Contact(Id = [SELECT Id FROM Contact WHERE LastName = 'Worker' AND Account.Name = 'Clone Source'].Id, ReportsToId = outside.Id);
        Clone_Job__c done = runToTheEnd(200);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        copy = [SELECT ReportsTo.LastName FROM Contact WHERE LastName = 'Worker' AND AccountId = :done.New_Root_Id__c];
        Assert.areEqual('Boss', copy.ReportsTo.LastName, 'A link that is set is not looked at again.');
    }

    @isTest
    static void shouldNotLoseALink_WhenTheSourceChangesWhileItWaits() {
        Account elsewhere = new Account(Name = 'Other employer');
        DeepCloneTestData.save(new List<SObject>{ elsewhere });
        Contact outside = new Contact(LastName = 'Other manager', AccountId = elsewhere.Id);
        DeepCloneTestData.save(new List<SObject>{ outside });
        // The first contact reports to the second one, which is copied in a later part.
        Id first = [SELECT Id FROM Contact WHERE LastName = 'Boss'].Id;
        Id second = [SELECT Id FROM Contact WHERE LastName = 'Worker'].Id;
        update new Contact(Id = second, ReportsToId = null);
        update new Contact(Id = first, ReportsToId = second);
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        q.excludeChildren = 'all';
        start(q);
        DeepCloneBackground.fullPart = 1;
        worker(1, null).doPart();
        Assert.areEqual(2, made(), 'The account and the first contact.');
        Assert.isNull([SELECT ReportsToId FROM Contact WHERE LastName = 'Boss' AND Account.Name = 'Clone Copy'].ReportsToId, 'Its manager has no copy yet, so the link waits.');

        // While it waits, the source gets a manager from outside the clone.
        update new Contact(Id = first, ReportsToId = outside.Id);
        Clone_Job__c done = runToTheEnd(1);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Contact copy = [SELECT ReportsToId FROM Contact WHERE LastName = 'Boss' AND AccountId = :done.New_Root_Id__c];
        Assert.areEqual(outside.Id, copy.ReportsToId, 'The copy has the manager its source has now. It does not end without one.');
    }

    @isTest
    static void shouldNameNoNewRecord_WhenChildrenAreCopiedIntoARecord() {
        Account target = new Account(Name = 'Clone Target');
        DeepCloneTestData.save(new List<SObject>{ target });
        DeepClonePreview.Request q = plan();
        q.setFields = null;
        q.targetParent = target.Id;
        start(q);
        Clone_Job__c done = runToTheEnd(200);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Assert.isNull(done.New_Root_Id__c, 'The target was there before: it is not a record this job made.');
        Assert.isTrue(done.Result__c.contains('NOT new'), done.Result__c);
        Assert.isFalse(done.Created_Ids__c.contains(String.valueOf(target.Id)), 'An undo by the list of made records leaves the target alone.');
        Assert.areEqual(2, [SELECT COUNT() FROM Contact WHERE AccountId = :target.Id], 'The contacts were copied into it.');
        Assert.areEqual(2, [SELECT COUNT() FROM Account WHERE Name LIKE 'Clone%'], 'No new account.');
    }

    @isTest
    static void shouldRunInTheBackground_WhenTheUserChoseIt() {
        DeepClonePreview.Request q = plan();
        DeepCloneTestData.backgroundAbove(500);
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

    @isTest
    static void shouldKeepASmallPartForItsLevelOnly_WhenALimitWasBroken() {
        start(plan());
        // The cases broke a limit before: they go one by one. The level after them starts with a full part again.
        DeepCloneBackground w = worker(1, 'copy.1');
        w.doPart();
        Assert.areEqual(2, made(), 'The account and one record of the next level.');
        w = w.afterPart(null);
        Assert.areEqual(1, w.part, 'The size that worked is kept for this level.');
        DeepClonePlan.infoCache.clear();
        w.doPart();
        Assert.areEqual(3, made(), 'One more record of that level.');
        w = w.afterPart(null);
        DeepClonePlan.infoCache.clear();
        w.doPart();
        Assert.areEqual(5, made(), 'Both records of the level after it in one part.');
        Assert.areEqual(200, w.part, 'Another level, a full part.');
    }

    @isTest
    static void shouldRefuseToStart_WhenThePlanDoesNotFitOnTheJob() {
        DeepClonePlan.Resolved r = new DeepClonePlan.Resolved();
        DeepClonePlan.Node n = new DeepClonePlan.Node();
        for (Integer i = 0; i < 6000; i++) { n.sourceIds.add(Id.valueOf('001000000' + String.valueOf(100000 + i))); }
        r.nodes.add(n);
        Test.startTest();
        Boolean fits = DeepCloneBackground.fits(r);
        Test.stopTest();
        Assert.isFalse(fits, 'Six thousand source records are more than one job can keep track of.');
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
        System.runAs(u) {
            start(q);
            done = runToTheEnd(200);
        }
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
        System.runAs(u) {
            start(q);
            failed = runToTheEnd(200);
        }
        assertNothingLeft(failed);
    }

    // ---- warnings ---------------------------------------------------------------------------

    @isTest
    static void shouldWarn_WhenASourceIsEditedWhileRunning() {
        Clone_Job__c running = start(plan());
        DeepCloneBackground.Work w = (DeepCloneBackground.Work) JSON.deserialize(running.Work__c, DeepCloneBackground.Work.class);
        w.startedAt = Datetime.now().addDays(-1);   // every source record is now newer than the start
        update as system new Clone_Job__c(Id = running.Id, Work__c = JSON.serialize(w));
        Clone_Job__c done = runToTheEnd(200);
        Assert.isTrue(done.Result__c.contains('Contact source records were edited while the clone was running'), done.Result__c);
    }

    @isTest
    static void shouldKeepFewWarnings_WhenThereAreMany() {
        Clone_Job__c running = start(plan());
        DeepCloneBackground.Work w = (DeepCloneBackground.Work) JSON.deserialize(running.Work__c, DeepCloneBackground.Work.class);
        w.startedAt = Datetime.now().addDays(-1);   // the next parts have two warnings of their own to add
        for (Integer i = 0; i < 19; i++) { w.warnings.add('Warning ' + i); }
        update as system new Clone_Job__c(Id = running.Id, Work__c = JSON.serialize(w));
        Clone_Job__c done = runToTheEnd(200);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Assert.isTrue(done.Result__c.contains('Warning 18'), done.Result__c);
        Assert.isTrue(done.Result__c.contains('more warnings than a clone job can keep'), 'It says that some were left out: ' + done.Result__c);
        Assert.areEqual(1, done.Result__c.countMatches('source records were edited while the clone was running'), 'Twenty are kept, then one line for the rest: ' + done.Result__c);
    }

    @isTest
    static void shouldWarn_WhenSalesforceFillsABlockedValueAgain() {
        // A case takes its account from its contact.
        DeepClonePlan.rulesForTest = new List<Clone_Rule__mdt>{ new Clone_Rule__mdt(Object__c = 'Case', Field__c = 'AccountId') };
        Case source = [SELECT Id FROM Case WHERE Subject = 'Parent case'];
        update new Case(Id = source.Id, ContactId = [SELECT Id FROM Contact WHERE LastName = 'Boss'].Id);
        DeepClonePreview.Request q = DeepCloneTestData.request(source.Id);
        DeepCloneTestData.backgroundAbove(0);
        start(q);
        Clone_Job__c done = runToTheEnd(200);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Assert.isTrue(done.Result__c.contains('Case > AccountId'), done.Result__c);
    }

    @isTest
    static void shouldCopyEveryLevel_WhenAListThatGoesOnIsCopiedInParts() {
        Id child = [SELECT Id FROM Case WHERE Subject = 'Child case'].Id;
        DeepCloneTestData.save(new List<SObject>{ new Case(Subject = 'Grandchild case', ParentId = child) });
        DeepClonePreview.Request q = DeepCloneTestData.request([SELECT Id FROM Case WHERE Subject = 'Parent case'].Id);
        DeepCloneTestData.levels(8);
        q.includeChildren = 'Cases*';
        q.setFields = 'Case.SuppliedName=copy';
        DeepCloneTestData.backgroundAbove(0);
        start(q);
        Clone_Job__c done = runToTheEnd(1);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Assert.areEqual(3, done.Record_Count__c, 'The case, its sub-case and the sub-case of that one.');
        Case lowest = [SELECT Parent.Subject, Parent.SuppliedName, Parent.ParentId FROM Case WHERE Subject = 'Grandchild case' AND SuppliedName = 'copy'];
        Assert.areEqual('Child case', lowest.Parent.Subject, 'Each level hangs under the level above it.');
        Assert.areEqual('copy', lowest.Parent.SuppliedName, 'Under the copy of it, not under the original.');
        Assert.areEqual(done.New_Root_Id__c, lowest.Parent.ParentId, 'And that one under the new top case.');
    }

    // ---- failures ---------------------------------------------------------------------------

    @isTest
    static void shouldDeleteWhatItMade_WhenAutomationFilledAListOfThePlan() {
        Opportunity deal = [SELECT Id FROM Opportunity WHERE Name = 'Open deal'];
        insert new OpportunityContactRole(OpportunityId = deal.Id, ContactId = [SELECT Id FROM Contact WHERE LastName = 'Worker'].Id);
        // A deal that names its first contact gets a contact role from Salesforce itself when it is saved.
        DeepClonePreview.Request q = DeepCloneTestData.request(deal.Id);
        q.setFields = 'Name=Deal copy; ContactId=' + [SELECT Id FROM Contact WHERE LastName = 'Boss'].Id;
        DeepCloneTestData.backgroundAbove(0);
        start(q);
        Assert.areEqual(1, [SELECT COUNT() FROM OpportunityContactRole WHERE Opportunity.Name = 'Deal copy'], 'The first part made the deal, and Salesforce its contact role.');
        Clone_Job__c failed = runToTheEnd(200);
        Assert.areEqual('Failed', failed.Status__c, '' + failed.Result__c);
        Assert.isTrue(failed.Error__c.contains('made 1 OpportunityContactRole record of its own'), failed.Error__c);
        Assert.areEqual(0, [SELECT COUNT() FROM Opportunity WHERE Name = 'Deal copy'], 'The new deal was deleted again.');
        Assert.areEqual(1, [SELECT COUNT() FROM OpportunityContactRole], 'Only the contact role of the source is left.');
    }

    @isTest
    static void shouldDeleteWhatItMade_WhenAPartFails() {
        DeepClonePreview.Request q = plan();
        q.setFields = 'Contact.Email=not-an-email';
        start(q);
        Assert.areEqual(2, [SELECT COUNT() FROM Account WHERE Name LIKE 'Clone%'], 'The account was made by the first part.');
        Clone_Job__c failed = runToTheEnd(200);
        assertNothingLeft(failed);
        Assert.isTrue(failed.Error__c.contains('Email'), 'The reason names the field: ' + failed.Error__c);
    }

    @isTest
    static void shouldDeleteWhatItMade_WhenASourceDisappears() {
        start(plan());
        delete [SELECT Id FROM Case WHERE Subject = 'Child case'];
        Clone_Job__c failed = runToTheEnd(200);
        assertNothingLeft(failed);
        Assert.isTrue(failed.Error__c.contains('while the clone was running'), failed.Error__c);
    }

    @isTest
    static void shouldDeleteWhatItMade_WhenASourceWasMovedToAnotherParent() {
        Account other = new Account(Name = 'Somewhere Else');
        DeepCloneTestData.save(new List<SObject>{ other });
        start(plan());
        // Between two parts someone moves a contact of the source to an account that is not part of the plan.
        update new Contact(Id = [SELECT Id FROM Contact WHERE LastName = 'Worker'].Id, AccountId = other.Id);
        Clone_Job__c failed = runToTheEnd(200);
        Assert.areEqual('Failed', failed.Status__c, '' + failed.Result__c);
        Assert.isTrue(failed.Error__c.contains('moved to another parent'), failed.Error__c);
        Assert.areEqual(1, [SELECT COUNT() FROM Contact WHERE AccountId = :other.Id], 'No copy landed on the account outside the plan.');
        Assert.areEqual(2, [SELECT COUNT() FROM Contact], 'No copy is left anywhere.');
    }

    @isTest
    static void shouldDeleteWhatItMade_WhenASourceMovesBetweenTwoParentsOfThePlan() {
        Id first = [SELECT Id FROM Contact WHERE LastName = 'Boss'].Id;
        Id second = [SELECT Id FROM Contact WHERE LastName = 'Worker'].Id;
        Id sourceCase = [SELECT Id FROM Case WHERE Subject = 'Parent case'].Id;
        update new Case(Id = sourceCase, ContactId = first);
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts, Contacts.Cases';
        q.excludeChildren = 'all';
        start(q);
        worker(200, null).doPart();
        Assert.areEqual(3, made(), 'The account and both contacts have been copied.');

        // Both contacts are part of the plan and have a copy. The case moves from one to the other.
        update new Case(Id = sourceCase, ContactId = second);
        Clone_Job__c failed = runToTheEnd(200);
        assertNothingLeft(failed);
        Assert.isTrue(failed.Error__c.contains('moved to another parent'), failed.Error__c);
        Assert.areEqual(2, [SELECT COUNT() FROM Case], 'No copy of the case under the wrong contact, or anywhere.');
        Assert.areEqual(second, [SELECT ContactId FROM Case WHERE Id = :sourceCase].ContactId, 'The source keeps its edit.');
    }

    @isTest
    static void shouldDeleteWhatItMade_WhenASourceNoLongerFitsTheFilter() {
        Id deal = [SELECT Id FROM Opportunity WHERE Name = 'Open deal'].Id;
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Opportunities';
        q.excludeChildren = 'all';
        q.childFilters = 'Opportunities=IsClosed = false';
        start(q);
        Assert.areEqual(1, made(), 'Only the account has been copied.');

        // The plan was for open deals only. This one is won before its part runs.
        update new Opportunity(Id = deal, StageName = DeepCloneTestData.WON_STAGE);
        Clone_Job__c failed = runToTheEnd(200);
        assertNothingLeft(failed);
        Assert.isTrue(failed.Error__c.contains('no longer fits the filter of the plan (IsClosed = false)'), failed.Error__c);
        Assert.areEqual(2, [SELECT COUNT() FROM Opportunity], 'No won deal was added.');
    }

    @isTest
    static void shouldDeleteWhatItMade_WhenAnAdminRuleChangesWhileRunning() {
        start(plan());
        DeepClonePlan.rulesForTest = new List<Clone_Rule__mdt>{ new Clone_Rule__mdt(Field__c = 'Email') };
        Clone_Job__c failed = runToTheEnd(200);
        assertNothingLeft(failed);
        Assert.isTrue(failed.Error__c.contains('An admin changed the rules'), failed.Error__c);
    }

    @isTest
    static void shouldDeleteWhatItMade_WhenRecordsHoldEachOther() {
        // Cases are copied before contacts. Once they are linked, the contacts can only be deleted after the cases.
        update new Case(Id = [SELECT Id FROM Case WHERE Subject = 'Parent case'].Id, ContactId = [SELECT Id FROM Contact WHERE LastName = 'Boss'].Id);
        start(plan());
        for (Integer i = 0; i < 3; i++) { worker(200, null).doPart(); }   // cases, contacts, links
        Assert.areEqual(2, [SELECT COUNT() FROM Case WHERE Contact.LastName = 'Boss'], 'The copied case is linked to the copied contact.');
        DeepCloneBackground w = worker(200, null);
        w.fails = 4;
        w.afterPart('Something unexpected');
        Assert.isFalse(job().Work__c.contains('sourceIds'), 'An undo does not carry the list of source records along.');
        assertNothingLeft(runToTheEnd(200));
        Assert.areEqual(2, [SELECT COUNT() FROM Case], 'Only the source cases.');
    }

    @isTest
    static void shouldTrySmallerParts_WhenALimitIsBroken() {
        start(plan());
        DeepCloneBackground next = worker(200, null).afterPart(LIMIT_ERROR);
        Assert.areEqual(50, next.part, 'A quarter of the part.');
        Assert.areEqual(1, next.fails, 'One part in a row that saved nothing.');
        Assert.areEqual('Running', job().Status__c, 'The job goes on.');
        worker(1, null).afterPart(LIMIT_ERROR);
        Assert.areEqual('Undoing', job().Status__c, 'One record alone breaks the limit: give up.');
        assertNothingLeft(runToTheEnd(200));
    }

    @isTest
    static void shouldWaitAndTryAgain_WhenARecordIsLocked() {
        start(plan());
        DeepCloneBackground w = worker(200, null);
        w.locked = true;
        DeepCloneBackground next = w.afterPart(null);
        Assert.areEqual(1, next.fails, 'A part that could not get its rows saved nothing.');
        Assert.areEqual(200, next.part, 'Waiting helps, a smaller part does not.');
        Assert.areEqual('Running', job().Status__c, 'The job goes on.');
        next.fails = 4;
        next.afterPart('UNABLE_TO_LOCK_ROW: unable to obtain exclusive access to this record');
        Assert.areEqual('Undoing', job().Status__c, 'Five parts in a row that saved nothing: give up.');
    }

    @isTest
    static void shouldNameTheKindOfError_WhenLinkingFails() {
        DmlException failure;
        try {
            insert new Contact();
        } catch (DmlException e) {
            failure = e;
        }
        Test.startTest();
        String text = DeepCloneEngine.linkError('Contact', failure);
        Test.stopTest();
        // The background waits and tries again when it reads UNABLE_TO_LOCK_ROW, so the kind of error must be in the text.
        Assert.isTrue(text.contains('linking them to each other failed. ' + failure.getDmlType(0) + ': '), text);
        Assert.isTrue(text.contains('REQUIRED_FIELD_MISSING'), text);
    }

    @isTest
    static void shouldSayCleanupIsNeeded_WhenTheUndoFailsToo() {
        start(plan());
        worker(1, null).afterPart(LIMIT_ERROR);
        Assert.isNull(worker(1, null).afterPart(LIMIT_ERROR), 'Nothing more is started.');
        Clone_Job__c failed = job();
        Assert.areEqual('CleanupNeeded', failed.Status__c, 'Not simply failed: a record is still there.');
        Assert.areEqual([SELECT Id FROM Account WHERE Name = 'Clone Copy'].Id, (Id) failed.Created_Ids__c, 'The job says what is left.');
        Assert.isTrue(failed.Error__c.contains('could NOT be deleted and still exist: 1'), failed.Error__c);
        DeepCloneRun.Response r = DeepCloneTestData.run(failed.Name, 0);
        Assert.areEqual('CleanupNeeded', r.status, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('still exist'), 'Nobody is told that nothing was saved: ' + r.resultMessage);
        Assert.areEqual('CleanupNeeded', job().Status__c, 'A call that starts plans does not touch this job.');
    }

    @isTest
    static void shouldCloseTheJob_WhenTheCleanupIsContinued() {
        start(plan());
        worker(200, null).doPart();
        worker(200, null).doPart();
        Assert.areEqual(5, made(), 'The account, the cases and the contacts.');
        worker(1, null).afterPart(LIMIT_ERROR);
        worker(1, null).afterPart(LIMIT_ERROR);
        Clone_Job__c failed = job();
        Assert.areEqual('CleanupNeeded', failed.Status__c, 'The undo gave up: ' + failed.Error__c);
        Assert.isTrue(failed.Error__c.contains('still exist: 5'), failed.Error__c);

        // Someone deletes one of the records by hand, then asks to continue the job.
        delete [SELECT Id FROM Case WHERE Subject = 'Child case' AND Account.Name = 'Clone Copy'];
        DeepCloneRun.Response r = DeepCloneTestData.continueJob(failed.Name);
        Assert.areEqual('Undoing', r.status, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('cleanup has been started again'), r.resultMessage);
        Clone_Job__c closed = runToTheEnd(200);
        assertNothingLeft(closed);
        Assert.isFalse(closed.Error__c.contains('could NOT be deleted'), 'The note about what was left is gone: ' + closed.Error__c);
        Assert.areEqual(2, [SELECT COUNT() FROM Case], 'Only the source cases.');
        Assert.areEqual('Failed', DeepCloneTestData.check(closed.Name).status, 'Nothing is left, and the job says so.');
    }

    // ---- one chain per job ------------------------------------------------------------------

    @isTest
    static void shouldReadOnly_WhenARunningJobIsAskedFor() {
        Clone_Job__c running = start(plan());
        DeepCloneRun.Response r = DeepCloneTestData.run(running.Name, 0);
        Assert.areEqual('Running', r.status, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('1 of 5 records so far'), r.resultMessage);
        Assert.areEqual(running.Chain__c, job().Chain__c, 'A job that is being worked on is left alone.');
        Assert.areEqual(1, made(), 'Asking copies nothing.');
    }

    @isTest
    static void shouldDoNothing_WhenAPartBelongsToAnotherChain() {
        Clone_Job__c running = start(plan());
        DeepCloneBackground late = new DeepCloneBackground(running.Id, 'a chain from before', 200, null);
        late.doPart();
        Assert.areEqual(1, made(), 'A part that turns up late copies nothing.');
        late.fails = 4;
        Assert.isNull(late.afterPart('Something unexpected'), 'And it starts nothing.');
        Assert.areEqual('Running', job().Status__c, 'It cannot give up a job that is no longer its own.');
    }

    @isTest
    static void shouldGoOn_WhenTheUserAsksToContinueAStoppedJob() {
        Clone_Job__c running = start(plan());
        String oldChain = running.Chain__c;
        worker(200, null).stop();
        Clone_Job__c stopped = job();
        Assert.isTrue(stopped.Stopped__c, 'Nothing works on the job any more.');
        Assert.areEqual('Stopped', DeepCloneTestData.check(stopped.Name).status, 'Looking at it says so, and changes nothing.');
        Assert.isTrue(job().Stopped__c, 'Still stopped after a look.');
        Assert.isTrue(DeepCloneTestData.preview(plan()).summary.contains(stopped.Name + ' is an earlier clone job that has stopped'), 'The next preview mentions it.');

        // A yes to another plan must not set this job in motion: a call that starts plans leaves it alone.
        DeepCloneRun.Response untouched = DeepCloneTestData.run(stopped.Name, 0);
        Assert.areEqual('Stopped', untouched.status, untouched.resultMessage);
        Assert.isTrue(job().Stopped__c, 'Still stopped: nothing was continued.');
        Assert.isNull(job().Chain__c, 'No chain was started.');

        DeepCloneRun.Response r = DeepCloneTestData.continueJob(stopped.Name);
        Assert.areEqual('Running', r.status, r.resultMessage);
        Assert.isTrue(r.resultMessage.contains('started again'), r.resultMessage);
        Clone_Job__c again = job();
        Assert.isFalse(again.Stopped__c, 'A new chain works on it.');
        Assert.areNotEqual(oldChain, again.Chain__c, 'The old chain is no longer the job\'s own.');
        Clone_Job__c done = runToTheEnd(200);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Assert.areEqual(5, done.Record_Count__c, 'It went on where it left off: nothing twice.');
    }

    // ---- the copy as the job ends ------------------------------------------------------------

    private static Id outsideManager() {
        Account elsewhere = new Account(Name = 'Other employer');
        DeepCloneTestData.save(new List<SObject>{ elsewhere });
        Contact outside = new Contact(LastName = 'Other manager', AccountId = elsewhere.Id);
        DeepCloneTestData.save(new List<SObject>{ outside });
        return outside.Id;
    }

    /** The first contact, by Id, reports to the second. Each is copied in a part of its own, so the link of the first one waits. */
    private static List<Contact> copyBothWithOneLinkWaiting() {
        List<Contact> source = [SELECT Id, LastName FROM Contact WHERE Account.Name = 'Clone Source' ORDER BY Id];
        update new Contact(Id = source[1].Id, ReportsToId = null);
        update new Contact(Id = source[0].Id, ReportsToId = source[1].Id);
        DeepClonePreview.Request q = plan();
        q.includeChildren = 'Contacts';
        q.excludeChildren = 'all';
        start(q);
        DeepCloneBackground.fullPart = 1;
        worker(1, null).doPart();
        worker(1, null).doPart();
        Assert.areEqual(3, made(), 'The account and both contacts.');
        Assert.areEqual(2, [SELECT COUNT() FROM Contact WHERE Account.Name = 'Clone Copy' AND ReportsToId = null], 'One link waits, and the other contact has no manager.');
        return source;
    }

    @isTest
    static void shouldSetTheLinkOfThePlan_WhenAWaitingCopyWasGivenAnotherOne() {
        Id outside = outsideManager();
        List<Contact> source = copyBothWithOneLinkWaiting();
        String firstName = source[0].LastName;
        Contact waiting = [SELECT Id FROM Contact WHERE LastName = :firstName AND Account.Name = 'Clone Copy'];
        // While the copy waits for its manager, someone gives it one from outside the clone. The source is as it was.
        update new Contact(Id = waiting.Id, ReportsToId = outside);
        Clone_Job__c done = runToTheEnd(1);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Contact copy = [SELECT ReportsTo.LastName, ReportsTo.AccountId FROM Contact WHERE Id = :waiting.Id];
        Assert.areEqual(source[1].LastName, copy.ReportsTo.LastName, 'A lookup that has a value is not for that reason the right one.');
        Assert.areEqual(done.New_Root_Id__c, copy.ReportsTo.AccountId, 'It points at the copy of its manager.');
        Assert.areEqual(1, [SELECT COUNT() FROM Contact WHERE Id = :outside], 'The contact outside the clone is left alone.');
    }

    @isTest
    static void shouldLeaveACopyAlone_WhenItsLinkNeverWaited() {
        Id outside = outsideManager();
        List<Contact> source = copyBothWithOneLinkWaiting();
        String firstName = source[0].LastName;
        String secondName = source[1].LastName;
        // The second contact had no manager when it was copied. Its source gets one afterwards.
        update new Contact(Id = source[1].Id, ReportsToId = outside);
        Clone_Job__c done = runToTheEnd(1);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Assert.isNull([SELECT ReportsToId FROM Contact WHERE LastName = :secondName AND AccountId = :done.New_Root_Id__c].ReportsToId,
            'Only the copy that waited is linked at the end. The other one keeps what its source had when it was copied.');
        Assert.isNotNull([SELECT ReportsToId FROM Contact WHERE LastName = :firstName AND AccountId = :done.New_Root_Id__c].ReportsToId, 'The one that waited is linked.');
    }

    @isTest
    static void shouldEmptyTheLink_WhenTheSourceHasNoneAnyMore() {
        Id outside = outsideManager();
        List<Contact> source = copyBothWithOneLinkWaiting();
        String firstName = source[0].LastName;
        Contact waiting = [SELECT Id FROM Contact WHERE LastName = :firstName AND Account.Name = 'Clone Copy'];
        // While the copy waits, its source loses its manager, and someone gives the copy one from outside the clone.
        update new Contact(Id = source[0].Id, ReportsToId = null);
        update new Contact(Id = waiting.Id, ReportsToId = outside);
        Clone_Job__c done = runToTheEnd(1);
        Assert.areEqual('Done', done.Status__c, '' + done.Error__c);
        Assert.isNull([SELECT ReportsToId FROM Contact WHERE Id = :waiting.Id].ReportsToId, 'The copy has what its source has now: no manager.');
        Assert.areEqual(1, [SELECT COUNT() FROM Contact WHERE Id = :outside], 'The contact outside the clone is left alone.');
    }

    @isTest
    static void shouldRefuseALink_WhenItIsNotOnTheRecordAfterTheSave() {
        List<Contact> source = [SELECT Id FROM Contact ORDER BY Id];
        update new Contact(Id = source[1].Id, ReportsToId = null);
        // What the clone has just saved, and what is on the record: automation that empties the lookup again looks like this.
        List<SObject> asSet = new List<SObject>{ new Contact(Id = source[1].Id, ReportsToId = source[0].Id) };
        String refusal;
        String stillThere;
        Test.startTest();
        try {
            DeepCloneEngine.requireLinks('Contact', new Set<String>(), asSet);
        } catch (DeepCloneEngine.CloneException e) {
            refusal = e.getMessage();
        }
        update asSet;
        DeepCloneEngine.requireLinks('Contact', new Set<String>(), asSet);
        // The other way round: the clone took the link off, and it is on the record again.
        SObject emptied = new Contact(Id = source[1].Id);
        emptied.put('ReportsToId', null);
        try {
            DeepCloneEngine.requireLinks('Contact', new Set<String>{ 'ReportsToId' }, new List<SObject>{ emptied });
        } catch (DeepCloneEngine.CloneException e) {
            stillThere = e.getMessage();
        }
        Test.stopTest();
        Assert.isNotNull(refusal, 'A link that is not there is not passed over.');
        Assert.isTrue(refusal.contains('Contact > ReportsToId') && refusal.contains('automation in this org changed it'), refusal);
        Assert.isNotNull(stillThere, 'Neither is a link that should be gone.');
        Assert.isTrue(stillThere.contains('Contact > ReportsToId'), stillThere);
    }

    @isTest
    static void shouldRefuseALink_WhenTheCopyCannotBeReadAgain() {
        List<Contact> source = [SELECT Id FROM Contact ORDER BY Id];
        List<SObject> asSet = new List<SObject>{ new Contact(Id = source[1].Id, ReportsToId = source[0].Id) };
        delete [SELECT Id FROM Contact WHERE Id = :source[1].Id];
        String refusal;
        Test.startTest();
        try {
            DeepCloneEngine.requireLinks('Contact', new Set<String>(), asSet);
        } catch (DeepCloneEngine.CloneException e) {
            refusal = e.getMessage();
        }
        Test.stopTest();
        Assert.isNotNull(refusal, 'A copy that is gone has no links to show.');
        Assert.isTrue(refusal.contains('could not be read again') && !refusal.contains('Contact > Id'), refusal);
    }

    @isTest
    static void shouldFail_WhenTheCopyWasDeletedBeforeTheJobEnds() {
        DeepClonePreview.Request q = plan();
        q.includeChildren = null;
        q.excludeChildren = 'all';
        Clone_Job__c running = start(q);
        Assert.areEqual('Running', running.Status__c, 'The account is made, and the job has not said done yet.');
        Id copyId = (Id) running.Created_Ids__c;
        delete [SELECT Id FROM Account WHERE Id = :copyId];
        Clone_Job__c failed = runToTheEnd(200);
        assertNothingLeft(failed);
        Assert.isTrue(failed.Error__c.contains('1 of the 1 Account records this clone had made no longer exist'), failed.Error__c);
        Assert.isNull(failed.New_Root_Id__c, 'No link to a record that is gone.');
    }

    @isTest
    static void shouldLeaveTheTargetAlone_WhenACopiedChildWasDeleted() {
        Account target = new Account(Name = 'Clone Target');
        DeepCloneTestData.save(new List<SObject>{ target });
        DeepClonePreview.Request q = plan();
        q.setFields = null;
        q.includeChildren = 'Contacts';
        q.excludeChildren = 'all';
        q.targetParent = target.Id;
        start(q);
        Assert.areEqual(2, [SELECT COUNT() FROM Contact WHERE AccountId = :target.Id], 'Both contacts were copied into the target.');
        delete [SELECT Id FROM Contact WHERE AccountId = :target.Id AND LastName = 'Worker'];
        Clone_Job__c failed = runToTheEnd(200);
        Assert.areEqual('Failed', failed.Status__c, '' + failed.Result__c);
        Assert.isTrue(failed.Error__c.contains('1 of the 2 Contact records this clone had made no longer exist'), failed.Error__c);
        Assert.isNull(failed.Created_Ids__c, 'The other copy was taken back.');
        Assert.areEqual(0, [SELECT COUNT() FROM Contact WHERE AccountId = :target.Id], 'Nothing of the clone is left in the target.');
        Assert.areEqual(1, [SELECT COUNT() FROM Account WHERE Id = :target.Id], 'The target was there before the clone, and it stays.');
    }

    @isTest
    static void shouldSayWhichRecordsWait_InFewCharacters() {
        String marks;
        Test.startTest();
        for (Integer i : new List<Integer>{ 0, 5, 4999 }) { marks = DeepCloneBackground.mark(marks, i); }
        Test.stopTest();
        Assert.areEqual(1250, marks.length(), 'Five thousand records, four to a character.');
        for (Integer i : new List<Integer>{ 0, 5, 4999 }) { Assert.isTrue(DeepCloneBackground.isMarked(marks, i), 'Marked: ' + i); }
        for (Integer i : new List<Integer>{ 1, 4, 6, 4998, 5000 }) { Assert.isFalse(DeepCloneBackground.isMarked(marks, i), 'Not marked: ' + i); }
        Assert.isFalse(DeepCloneBackground.isMarked(null, 0), 'No marks, nothing waits.');
    }

    // ---- between two versions, and a job that cannot be locked --------------------------------

    @isTest
    static void shouldTakeTheJobBack_WhenAnEarlierVersionStartedIt() {
        Clone_Job__c running = start(plan());
        // The notes of a job as the version before wrote them: no format, and the waiting lookups as a list.
        Map<String, Object> notes = (Map<String, Object>) JSON.deserializeUntyped(running.Work__c);
        notes.remove('format');
        notes.remove('waits');
        notes.put('waiting', new List<String>{ '1.ReportsToId' });
        update as system new Clone_Job__c(Id = running.Id, Work__c = JSON.serialize(notes));
        Clone_Job__c failed = runToTheEnd(200);
        assertNothingLeft(failed);
        Assert.isTrue(failed.Error__c.contains('started with an earlier version'), failed.Error__c);
    }

    @isTest
    static void shouldNotForgetToGiveUp_WhenTheJobCannotBeLocked() {
        start(plan());
        DeepCloneBackground w = worker(200, null);
        w.fails = 4;
        DeepCloneBackground.lockFails = true;
        DeepCloneBackground next = w.afterPart('Something unexpected');
        Assert.areEqual('Running', job().Status__c, 'The job could not be locked, so nothing is on it yet.');
        Assert.areEqual(5, next.fails, 'The decision stands: the count does not start again.');
        next.doPart();
        Assert.isTrue(next.locked, 'A part that cannot lock the job does nothing.');
        DeepCloneBackground.lockFails = false;
        next.afterPart(null);
        Assert.areEqual('Undoing', job().Status__c, 'As soon as the job can be locked, it is given up.');
        assertNothingLeft(runToTheEnd(200));
    }
}
