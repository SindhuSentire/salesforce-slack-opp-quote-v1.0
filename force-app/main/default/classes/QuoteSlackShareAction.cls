public with sharing class QuoteSlackShareAction {

    public class Request {
        @InvocableVariable(required=true label='Quote Id') public Id quoteId;
    }
    public class Result {
        @InvocableVariable(label='Success') public Boolean success;
        @InvocableVariable(label='Message') public String message;
    }

    @InvocableMethod(label='Share Quote PDF to Slack'
        description='Posts the latest Quote PDF in the Opportunity Slack channel and asks the customer to sign and upload it in the same thread.'
        callout=true)
    public static List<Result> run(List<Request> requests) {
        List<Result> out = new List<Result>();
        for (Request r : requests) out.add(share(r.quoteId));
        return out;
    }

    private static Result share(Id quoteId) {
        Result res = new Result();
        res.success = false;
        try {
            Quote q = [SELECT Id, QuoteNumber, OpportunityId, Opportunity.Name,
                              Opportunity.Slack_Channel_Id__c, ContactId, Contact.FirstName
                       FROM Quote WHERE Id = :quoteId];
            String channel = q.Opportunity.Slack_Channel_Id__c;
            if (String.isBlank(channel)) {
                res.message = 'The opportunity has no Slack channel yet.';
                return res;
            }
            List<QuoteDocument> docs = [SELECT Id, Name, Document FROM QuoteDocument
                                        WHERE QuoteId = :quoteId ORDER BY CreatedDate DESC LIMIT 1];
            if (docs.isEmpty()) {
                res.message = 'No PDF on this quote yet. Click "Create PDF" → "Save to Quote" first.';
                return res;
            }

            String hello = (q.ContactId != null && q.Contact.FirstName != null) ? 'Hi ' + q.Contact.FirstName + ',' : 'Hi team,';
            String text = hello + ' your quote *' + q.QuoteNumber + '* for *' + q.Opportunity.Name
                + '* is attached in this thread :page_facing_up:\n'
                + '*To accept:* 1) open the thread and download the PDF  2) sign it (Adobe Acrobat Reader → Fill & Sign, or Preview on Mac)  '
                + '3) upload the signed PDF *as a reply in this thread*.\nWe will confirm here as soon as it arrives.';

            // ---- callouts first ----
            Map<String, Object> msg = SlackApi.post('chat.postMessage',
                new Map<String, Object>{ 'channel' => channel, 'text' => text });
            if (msg.get('ok') != true) throw new CalloutException('chat.postMessage: ' + msg.get('error'));
            String ts = (String) msg.get('ts');
            String fileId = SlackApi.shareFile(channel, ts, 'Quote-' + q.QuoteNumber + '.pdf',
                                               'Quote ' + q.QuoteNumber, docs[0].Document, null);

            // ---- DML after callouts ----
            // Quote Status is not read or changed. The Slack fields alone track the share.
            update new Quote(Id = q.Id, Slack_Quote_Message_Ts__c = ts,
                             Slack_Quote_File_Id__c = fileId, Slack_Sync_Error__c = null,
                             Signed_Quote_Received__c = null, Slack_Signed_File_Id__c = null);
            SignedQuoteWatcher.ensureScheduled();

            res.success = true;
            res.message = 'Quote ' + q.QuoteNumber + ' shared in Slack. Waiting for the signed copy.';
        } catch (Exception e) {
            res.message = 'Could not share the quote: ' + e.getMessage();
        }
        return res;
    }
}