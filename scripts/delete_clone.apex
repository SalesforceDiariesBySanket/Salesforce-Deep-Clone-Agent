// Deletes the records ONE clone job created. The source records are not touched, and neither is a
// record that children were copied into. For a job that says "Cleanup needed" it deletes what that
// job left behind.
// Records you added to the copy afterwards may be deleted with their parent.
// It deletes up to 2,000 records at a time, newest first. After a larger clone, run it again
// until it says that nothing is left.
// Run it with:  sf apex run -o <org alias> -f scripts/delete_clone.apex
String jobNumber = '';           // for example: CLONE-0007

List<Clone_Job__c> jobs = [SELECT Name, Created_Ids__c FROM Clone_Job__c WHERE Name = :jobNumber AND Status__c IN ('Done', 'Failed', 'CleanupNeeded')];
System.assertEquals(1, jobs.size(), 'No finished clone job "' + jobNumber + '". Set jobNumber at the top of this file.');

// Newest first, so children go before their parents. Records that are already gone are skipped.
List<Schema.SObjectType> order = new List<Schema.SObjectType>();
Map<Schema.SObjectType, List<Id>> idsByType = new Map<Schema.SObjectType, List<Id>>();
List<String> created = String.isBlank(jobs[0].Created_Ids__c) ? new List<String>() : jobs[0].Created_Ids__c.split(',');
for (Integer i = created.size() - 1; i >= 0; i--) {
    Id recordId = (Id) created[i];
    Schema.SObjectType t = recordId.getSObjectType();
    if (!idsByType.containsKey(t)) { idsByType.put(t, new List<Id>()); order.add(t); }
    idsByType.get(t).add(recordId);
}
Integer deleted = 0;
String problem = '';
// Three rounds: a contact, for example, can only go once the case that points at it is gone.
for (Integer round = 0; round < 3; round++) {
    problem = '';
    for (Schema.SObjectType t : order) {
        Integer room = 2000 - deleted;
        if (room <= 0) { break; }
        List<Id> ids = idsByType.get(t);
        List<SObject> rows = Database.query('SELECT Id FROM ' + t + ' WHERE Id IN :ids LIMIT :room');
        for (Database.DeleteResult r : Database.delete(rows, false)) {
            if (r.isSuccess()) { deleted++; } else { problem = r.getErrors()[0].getMessage(); }
        }
    }
    if (problem == '') { break; }
}
System.debug(LoggingLevel.ERROR, '\nRecords of ' + jobNumber + ' deleted: ' + deleted +
    (deleted >= 2000 ? '. There may be more: run this again.' : problem != '' ? '. Some could not be deleted: ' + problem : '. Nothing is left.'));
