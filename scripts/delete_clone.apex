// Deletes the records ONE clone job created. The source records are not touched.
// Records you added to the copy afterwards may be deleted with their parent.
// Run it with:  sf apex run -o <org alias> -f scripts/delete_clone.apex
String jobNumber = '';           // for example: CLONE-0007

List<Clone_Job__c> jobs = [SELECT Name, Created_Ids__c FROM Clone_Job__c WHERE Name = :jobNumber AND Status__c = 'Done'];
System.assertEquals(1, jobs.size(), 'No finished clone job "' + jobNumber + '". Set jobNumber at the top of this file.');

List<Schema.SObjectType> order = new List<Schema.SObjectType>();
Map<Schema.SObjectType, List<Id>> idsByType = new Map<Schema.SObjectType, List<Id>>();
for (String s : jobs[0].Created_Ids__c.split(',')) {
    Id recordId = (Id) s;
    Schema.SObjectType t = recordId.getSObjectType();
    if (!idsByType.containsKey(t)) { idsByType.put(t, new List<Id>()); order.add(t); }
    idsByType.get(t).add(recordId);
}
Integer deleted = 0;
for (Integer i = order.size() - 1; i >= 0; i--) {      // deepest level first
    List<Id> ids = idsByType.get(order[i]);
    List<SObject> rows = Database.query('SELECT Id FROM ' + order[i] + ' WHERE Id IN :ids');
    delete rows;
    deleted += rows.size();
}
System.debug(LoggingLevel.ERROR, '\nDELETED ' + deleted + ' records created by ' + jobNumber + '.');
