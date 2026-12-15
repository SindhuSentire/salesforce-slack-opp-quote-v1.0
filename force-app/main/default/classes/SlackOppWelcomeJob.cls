/**
 * Posts the welcome message for an Opportunity into the channel it already has
 * (the channel created for its Lead). No new channel is created.
 * One callout per Opportunity; 90 per job.
 */
public with sharing class SlackOppWelcomeJob implements Queueable, Database.AllowsCallouts {

    public static final Integer BATCH_SIZE = 90;

    private List<Id> oppIds;
    public SlackOppWelcomeJob(List<Id> oppIds) { this.oppIds = oppIds; }

    public void execute(QueueableContext ctx) {
        List<Id> thisJob = new List<Id>();
        List<Id> nextJob = new List<Id>();
        for (Integer i = 0; i < oppIds.size(); i++) {
            if (i < BATCH_SIZE) thisJob.add(oppIds[i]); else nextJob.add(oppIds[i]);
        }

        String baseUrl = URL.getOrgDomainUrl().toExternalForm();
        List<Opportunity> errors = new List<Opportunity>();

        for (Opportunity o : [
                SELECT Id, Name, StageName, Amount, Owner.Name, Slack_Channel_Id__c
                FROM Opportunity
                WHERE Id IN :thisJob AND Slack_Channel_Id__c != null]) {
            try {
                String amount = o.Amount == null ? '-' : o.Amount.format();
                String text = 'Welcome! Opportunity ' + o.Name + ' has been created from this lead.'
                    + ' Stage: ' + o.StageName + ', Amount: ' + amount + ', Owner: ' + o.Owner.Name
                    + '\n' + baseUrl + '/' + o.Id;

                Map<String, Object> r = SlackApi.post('chat.postMessage', new Map<String, Object>{
                    'channel' => o.Slack_Channel_Id__c, 'text' => text });
                if (r.get('ok') != true) {
                    throw new CalloutException('chat.postMessage failed: ' + r.get('error'));
                }
            } catch (Exception e) {
                errors.add(new Opportunity(Id = o.Id, Slack_Error__c = e.getMessage().left(255)));
            }
        }

        Database.update(errors, false);

        if (!nextJob.isEmpty() && !Test.isRunningTest()) {
            System.enqueueJob(new SlackOppWelcomeJob(nextJob));
        }
    }
}