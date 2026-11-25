package com.roshka.sifen.test.de;

import com.roshka.sifen.core.fields.response.de.TxContenDE;
import com.roshka.sifen.internal.response.SifenObjectFactory;
import java.io.ByteArrayInputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import javax.xml.parsers.DocumentBuilderFactory;
import org.junit.Assert;
import org.junit.Test;
import org.w3c.dom.Document;
import org.w3c.dom.Node;

/**
 * SIFEN can answer a DE query with whitespace, line breaks or comments between elements. Those
 * nodes have no local name and must be skipped, not dispatched to setValueFromChildNode.
 */
public class NodosNoElementoTest {

    private static final String MUESTRA = "src/test/resources/tests/factura-simple-00.xml";
    private static final String CDC = "01800138848001001123456412018121817819792239";

    private static String muestra() throws Exception {
        return new String(Files.readAllBytes(Paths.get(MUESTRA)), StandardCharsets.UTF_8);
    }

    /** Parses the sample and returns its xDE node, the same shape as xContenDE in a query. */
    private static Node contenido(String xml) throws Exception {
        DocumentBuilderFactory factory = DocumentBuilderFactory.newInstance();
        factory.setNamespaceAware(true);
        Document doc =
                factory.newDocumentBuilder()
                        .parse(new ByteArrayInputStream(xml.getBytes(StandardCharsets.UTF_8)));
        return doc.getElementsByTagNameNS("*", "xDE").item(0);
    }

    @Test
    public void respuestaConEspaciosYComentariosDevuelveElDE() throws Exception {
        TxContenDE contenido = SifenObjectFactory.getFromNode(contenido(muestra()), TxContenDE.class);

        Assert.assertNotNull(contenido.getDE());
        Assert.assertEquals(CDC, contenido.getDE().getId());
        Assert.assertEquals("1234564", contenido.getDE().getgTimb().getdNumDoc());
    }

    @Test
    public void respuestaCompactaSigueDevolviendoElMismoDE() throws Exception {
        String compacta = muestra().replaceAll("(?s)<!--.*?-->", "").replaceAll(">\\s+<", "><");

        TxContenDE contenido = SifenObjectFactory.getFromNode(contenido(compacta), TxContenDE.class);

        Assert.assertEquals(CDC, contenido.getDE().getId());
        Assert.assertEquals("1234564", contenido.getDE().getgTimb().getdNumDoc());
    }
}
