package com.roshka.sifen.test.de;

import com.roshka.sifen.core.SifenConfig;
import com.roshka.sifen.core.beans.DocumentoElectronico;
import com.roshka.sifen.core.fields.request.de.TgTotSub;
import com.roshka.sifen.core.types.TTiDE;
import com.roshka.sifen.internal.ctx.GenerationCtx;
import com.roshka.sifen.internal.helpers.SoapHelper;
import java.math.BigDecimal;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import javax.xml.soap.SOAPElement;
import org.junit.Assert;
import org.junit.Test;

/**
 * El redondeo del total es un dato de entrada (0 por defecto): la librería no lo calcula sola. El
 * usuario lo aprueba en la aplicación y el documento lo lleva tal cual.
 */
public class RedondeoDeEntradaTest {

    private static final String MUESTRA = "src/test/resources/tests/factura-simple-00.xml";

    private static String muestra() throws Exception {
        // El parser de la librería espera el XML compacto y sin comentarios, como lo generan las
        // aplicaciones.
        return new String(Files.readAllBytes(Paths.get(MUESTRA)), StandardCharsets.UTF_8)
                .replaceAll("(?s)<!--.*?-->", "")
                .replaceAll(">\\s+<", "><");
    }

    private static String texto(SOAPElement de, String etiqueta) {
        return de.getElementsByTagName(etiqueta).item(0).getTextContent();
    }

    private static BigDecimal valor(SOAPElement de, String etiqueta) {
        return new BigDecimal(de.getElementsByTagName(etiqueta).item(0).getTextContent());
    }

    /**
     * Arma el grupo de totales (gTotSub) como lo hace el envío: primero los ítems, que calculan sus
     * valores, y después los totales. Se evita el resto de setupDE, que necesita un firmador.
     */
    private static SOAPElement totales(String xml) throws Exception {
        DocumentoElectronico de = new DocumentoElectronico(xml);
        SifenConfig config = new SifenConfig();
        SOAPElement elemento = SoapHelper.createSoapMessage().getSOAPBody().addChildElement("DE");
        TTiDE iTiDE = de.getgTimb().getiTiDE();
        de.getgDtipDE()
                .setupSOAPElements(
                        GenerationCtx.getDefaultFromConfig(config),
                        elemento,
                        iTiDE,
                        de.getgDatGralOpe());
        de.getgTotSub()
                .setupSOAPElements(
                        elemento, iTiDE, de.getgDtipDE(), de.getgDatGralOpe().getgOpeCom());
        return elemento;
    }

    @Test
    public void sinRedondeoDeEntradaElDocumentoNoRedondeaSolo() throws Exception {
        SOAPElement mensaje = totales(muestra());

        BigDecimal totOpe = valor(mensaje, "dTotOpe");
        // La muestra debe tener un total que no sea múltiplo de 50, si no la prueba no dice nada.
        Assert.assertNotEquals(
                "la muestra no sirve: su total ya es múltiplo de 50",
                0,
                totOpe.remainder(BigDecimal.valueOf(50)).signum());
        Assert.assertEquals(0, valor(mensaje, "dRedon").signum());
        Assert.assertEquals(0, totOpe.compareTo(valor(mensaje, "dTotGralOpe")));
    }

    @Test
    public void elRedondeoIngresadoSeDescuentaDelTotal() throws Exception {
        String xml = muestra().replaceAll("<dRedon>[^<]*</dRedon>", "<dRedon>20</dRedon>");

        SOAPElement mensaje = totales(xml);

        BigDecimal totOpe = valor(mensaje, "dTotOpe");
        Assert.assertEquals(0, BigDecimal.valueOf(20).compareTo(valor(mensaje, "dRedon")));
        Assert.assertEquals(
                0,
                totOpe.subtract(BigDecimal.valueOf(20)).compareTo(valor(mensaje, "dTotGralOpe")));
    }

    @Test
    public void unRedondeoCeroConDecimalesNoCambiaElTextoDelTotal() throws Exception {
        // La muestra trae <dRedon>0.0</dRedon>: la escala de la entrada no debe llegar al total.
        SOAPElement mensaje = totales(muestra());

        Assert.assertEquals(texto(mensaje, "dTotOpe"), texto(mensaje, "dTotGralOpe"));
        Assert.assertFalse(texto(mensaje, "dTotGralOpe").endsWith(".0"));
    }

    @Test(expected = IllegalArgumentException.class)
    public void unRedondeoNegativoSeRechaza() {
        new TgTotSub().setdRedon(BigDecimal.valueOf(-1));
    }
}
