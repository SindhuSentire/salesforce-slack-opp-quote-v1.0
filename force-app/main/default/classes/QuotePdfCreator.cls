public class QuotePdfCreator {

    public class Request {
        @InvocableVariable(label='Quote ID' required=true)
        public Id quoteId;

        @InvocableVariable(label='Quote Template ID' required=false)
        public String templateId;
    }

    @InvocableMethod(label='Generate Quote PDF' description='Creates a QuoteDocument PDF using your Quote Template')
    public static void generatePdf(List<Request> requests) {
        for (Request req : requests) {
            // Defaults to your template ID (0EHak00000TZ0jK) if not passed from Flow
            String targetTemplateId = String.isNotBlank(req.templateId) ? req.templateId : '0EHak00000TZ0jK';
            createQuotePdfAsync(req.quoteId, targetTemplateId);
        }
    }

    @future(callout=true)
    private static void createQuotePdfAsync(Id quoteId, String templateId) {
        String pdfUrl = '/quote/quoteTemplateDataViewer.apexp?id=' + quoteId +
                        '&headerHeight=190&footerHeight=188' +
                        '&summlid=' + templateId + '#toolbar=1&navpanes=0&zoom=90';

        PageReference pdfPage = new PageReference(pdfUrl);

        QuoteDocument qd = new QuoteDocument();
        qd.QuoteId = quoteId;
        qd.Document = Test.isRunningTest() ? Blob.valueOf('Test PDF') : pdfPage.getContentAsPDF();

        insert qd;
    }
}