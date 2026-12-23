// Smoke test: previews and runs one real clone, checks the result, then rolls everything back.
// Nothing is saved. Run it with:  sf apex run -o <org alias> -f scripts/smoke_test.apex
//
// Put a record Id here, or leave it empty to use the newest account in the org.
String sourceRecord = '';
String includeChildren = '';     // for example: Contacts, Opportunities
String allowedObjects = 'Account,Opportunity,Case';

if (String.isBlank(sourceRecord)) { sourceRecord = [SELECT Id FROM Account ORDER BY CreatedDate DESC LIMIT 1].Id; }
Savepoint sp = Database.setSavepoint();
String report = '';
try {
    DeepClonePreview.Request p = new DeepClonePreview.Request();
    p.sourceRecord = sourceRecord;
    p.includeChildren = includeChildren;
    p.maxDepth = 3;
    p.maxRecords = 500;
    p.allowedObjects = allowedObjects;
    DeepClonePreview.Response preview = DeepClonePreview.preview(new List<DeepClonePreview.Request>{ p })[0];
    System.assert(preview.ok, preview.summary);
    report += preview.summary + '\n\n';

    DeepCloneRun.Request q = new DeepCloneRun.Request();
    q.jobNumber = preview.jobNumber;
    q.draftValidMinutes = 60;

    q.minReadSeconds = 15;
    DeepCloneRun.Response early = DeepCloneRun.run(new List<DeepCloneRun.Request>{ q })[0];
    System.assertEquals('TooSoon', early.status, 'A run right after its preview must be refused');

    q.minReadSeconds = 0;
    DeepCloneRun.Response first = DeepCloneRun.run(new List<DeepCloneRun.Request>{ q })[0];
    System.assertEquals('Done', first.status, first.resultMessage);
    report += first.resultMessage + '\n\n';

    Clone_Job__c job = [SELECT Record_Count__c, Created_Ids__c FROM Clone_Job__c WHERE Name = :preview.jobNumber];
    System.assertEquals(preview.recordCount, job.Record_Count__c, 'The run must create what the preview said');

    DeepCloneRun.Response again = DeepCloneRun.run(new List<DeepCloneRun.Request>{ q })[0];
    System.assertEquals(first.newRecordId, again.newRecordId, 'A second run must return the first result');
    System.assertEquals(job.Created_Ids__c, [SELECT Created_Ids__c FROM Clone_Job__c WHERE Name = :preview.jobNumber].Created_Ids__c,
        'A second run must copy nothing');
    report += 'SMOKE TEST PASSED. Everything above was rolled back.';
} finally {
    Database.rollback(sp);
}
System.debug(LoggingLevel.ERROR, '\n' + report);
