public with sharing class CheckSignedQuoteAction {
    public class Request {
        @InvocableVariable(label='Quote Number' description='Quote number if the user gives one, e.g. 00000045.') public String quoteNumber;
        @InvocableVariable(label='Opportunity Name' description='Opportunity or account name, e.g. Eastbrook. Used when no quote number is given.') public String opportunityName;
    }
    public class Result {
        @InvocableVariable(label='Message') public String message;
    }

    @InvocableMethod(label='Check and Sync Signed Quote'
        description='Looks in the opportunity Slack channel for the customer-signed quote and, if found, saves it to Salesforce and marks the Quote Accepted.'
        callout=true)
    public static List<Result> run(List<Request> reqs) {
        List<Result> out = new List<Result>();
        for (Request r : reqs) {
            Result res = new Result();
            Set<Id> ids = new Set<Id>();
            if (String.isNotBlank(r.quoteNumber)) {
                for (Quote q : [SELECT Id FROM Quote WHERE QuoteNumber = :r.quoteNumber.trim()]) ids.add(q.Id);
            } else if (String.isNotBlank(r.opportunityName)) {
                String nameFilter = '%' + r.opportunityName.trim() + '%';
                for (Quote q : [SELECT Id FROM Quote WHERE (Status = 'Presented' OR Status = 'Approved') AND Slack_Quote_Message_Ts__c != null
                                AND (Opportunity.Name LIKE :nameFilter OR Opportunity.Account.Name LIKE :nameFilter)
                                ORDER BY LastModifiedDate DESC LIMIT 1]) ids.add(q.Id);
            }
            if (ids.isEmpty()) {
                res.message = 'No quote waiting for a customer signature was found. Was it shared on Slack (Status Presented)?';
            } else {
                List<String> lines = new List<String>();
                for (SignedQuoteSync.Outcome o : SignedQuoteSync.run(ids)) lines.add(o.message);
                res.message = lines.isEmpty() ? 'That quote is not waiting for a signature (already Accepted or not shared).' : String.join(lines, '\n');
            }
            out.add(res);
        }
        return out;
    }
}