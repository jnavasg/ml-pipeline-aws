**free
// ===========================================================================
// FBL110 - Consulta y liberación de fondos bloqueados (retenciones)
// ---------------------------------------------------------------------------
// Pantalla : FBL110D (DSPF)
// Tablas   : FONBLQ, CUENTAS, TIPOBLQ (biblioteca SISFON, ver FONDOS.sql)
//
// Flujo
//   1. Consulta por cédula o nro. de cuenta, rango de fechas, tipo de
//      bloqueo y días mínimos. Lista ordenada por días (más antiguo primero).
//   2. Opción L en una o varias filas + Enter -> ventana "Liberar (Si/No)".
//      Si -> libera todas las marcadas en una sola transacción, muestra
//      "n retenciones liberadas" y vuelve a consultar (nuevo resultado).
//   3. Opción 5 -> detalle del bloqueo. F6 en el detalle libera ese bloqueo
//      con la misma ventana de confirmación.
//
// Compilación (ver LEEME.txt):
//   CRTSQLRPGI OBJ(MILIB/FBL110) SRCSTMF('/home/<usuario>/FBL110.sqlrpgle')
//              OBJTYPE(*PGM) COMMIT(*CHG) DBGVIEW(*SOURCE)
//
// Requiere IBM i 7.3 o superior (RPG totalmente libre, **FREE).
// ===========================================================================

ctl-opt dftactgrp(*no) actgrp(*new)
        option(*srcstmt : *nodebugio)
        datfmt(*iso) timfmt(*iso)
        text('Consulta y liberación de fondos bloqueados');

dcl-f FBL110D workstn indds(ind) sfile(SFL01 : rrn);

// ---------------------------------------------------------------------------
// Indicadores de la pantalla (INDARA)
// ---------------------------------------------------------------------------
dcl-ds ind qualified;
  salir       ind pos(3);     // F3
  renovar     ind pos(5);     // F5
  liberarF6   ind pos(6);     // F6 en el detalle
  cancelar    ind pos(12);    // F12
  sflDsp      ind pos(31);
  sflDspCtl   ind pos(32);
  sflClr      ind pos(33);
  sflEnd      ind pos(34);
  diasRojo    ind pos(40);    // más de 180 días
  diasAmar    ind pos(41);    // de 91 a 180 días
  errDesde    ind pos(52);
  errHasta    ind pos(53);
  errTipo     ind pos(54);
  errResp     ind pos(55);
  sflNxtChg   ind pos(60);
  errOpc      ind pos(61);
end-ds;

// ---------------------------------------------------------------------------
// Constantes
// ---------------------------------------------------------------------------
dcl-c MAX_SFL     9999;
dcl-c DIAS_ROJO   180;
dcl-c DIAS_AMAR   90;
dcl-c MINUS       'abcdefghijklmnopqrstuvwxyz';
dcl-c MAYUS       'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
dcl-c ESTADO_ACT  'ACTIVO';
dcl-c ESTADO_LIB  'LIBERADO';

// ---------------------------------------------------------------------------
// Variables globales
// ---------------------------------------------------------------------------
dcl-s rrn         packed(4 : 0);
dcl-s totFilas    int(10);              // total de bloqueos encontrados
dcl-s fin         ind inz(*off);

// Filtros aplicados en la última carga (para detectar cambios)
dcl-ds filtroAnt qualified;
  clave  char(20);
  desde  char(8);
  hasta  char(8);
  tipo   char(4);
  dias   zoned(3 : 0);
end-ds;

// Bloqueos marcados con L en la última lectura del subarchivo
dcl-s idsLib      int(20) dim(MAX_SFL);
dcl-s cantLib     int(10);

// ===========================================================================
// Programa principal
// ===========================================================================
exec sql set option commit = *chg, naming = *sys,
                    datfmt = *iso, closqlcsr = *endmod;

CFKEY  = *blanks;
CDESDE = *blanks;
CHASTA = *blanks;
CTIPO  = '*ALL';
CDIAS  = 30;
FMSG   = *blanks;

cargarSubarchivo();

dow not fin;
  write FOOTER;
  exfmt CTL01;
  FMSG = *blanks;
  limpiarErroresFiltro();

  select;
    when ind.salir or ind.cancelar;
      fin = *on;

    when ind.renovar;
      if validarFiltros();
        cargarSubarchivo();
      endif;

    when filtrosCambiaron();
      if validarFiltros();
        cargarSubarchivo();
      endif;

    other;
      procesarOpciones();
  endsl;
enddo;

exec sql commit;
*inlr = *on;
return;

// ===========================================================================
// cargarSubarchivo: ejecuta la consulta y llena el subarchivo
// ===========================================================================
dcl-proc cargarSubarchivo;

  dcl-ds fila qualified;
    id      int(20);
    nroCta  char(20);
    fecBlq  date;
    dias    int(10);
    monto   packed(15 : 2);
    estado  char(10);
    tipBlq  char(3);
    desBlq  char(30);
    oficio  char(20);
    usrBlq  char(10);
  end-ds;

  dcl-s wClave  char(20);
  dcl-s wTipo   char(4);
  dcl-s wDias   int(10);
  dcl-s wDesde  date;
  dcl-s wHasta  date;
  dcl-s totMon  packed(17 : 2);

  // Limpiar subarchivo
  ind.sflDsp    = *off;
  ind.sflDspCtl = *off;
  ind.sflClr    = *on;
  write CTL01;
  ind.sflClr    = *off;

  rrn      = 0;
  totFilas = 0;
  totMon   = 0;

  // Parámetros de la consulta
  wClave = CFKEY;
  wTipo  = CTIPO;
  wDias  = CDIAS;
  wDesde = d'0001-01-01';
  wHasta = d'9999-12-31';
  if CDESDE <> *blanks;
    wDesde = %date(CDESDE : *dmy/);
  endif;
  if CHASTA <> *blanks;
    wHasta = %date(CHASTA : *dmy/);
  endif;

  exec sql declare cBloqueos cursor for
    select b.BLQID,
           b.NROCTA,
           b.FECBLQ,
           days(current date) - days(b.FECBLQ),
           b.MONTO,
           b.ESTADO,
           b.TIPBLQ,
           coalesce(t.DESCRIP, ''),
           b.NROOFI,
           b.USRBLQ
      from FONBLQ b
      join CUENTAS c on c.NROCTA = b.NROCTA
      left join TIPOBLQ t on t.TIPBLQ = b.TIPBLQ
     where b.ESTADO = 'ACTIVO'
       and (:wClave = '' or b.NROCTA = :wClave or c.CEDULA = :wClave)
       and (:wTipo = '*ALL' or :wTipo = '' or b.TIPBLQ = :wTipo)
       and days(current date) - days(b.FECBLQ) >= :wDias
       and b.FECBLQ between :wDesde and :wHasta
     order by b.FECBLQ, b.BLQID
     for read only;

  exec sql open cBloqueos;
  if sqlcode < 0;
    FMSG = 'Error al consultar los bloqueos. SQLSTATE ' + sqlstate;
    FTOTREG = 0;
    FTOTMON = 0;
    ind.sflDspCtl = *on;               // la cabecera siempre se muestra
    return;
  endif;

  exec sql fetch next from cBloqueos into :fila;
  dow sqlcode = 0;
    totFilas += 1;
    totMon   += fila.monto;

    if rrn < MAX_SFL;
      rrn = rrn + 1;
      SFBLQID  = fila.id;
      SFOPC    = *blanks;
      SFNROCTA = fila.nroCta;
      SFFECBLQ = %char(fila.fecBlq : *dmy/);
      SFDIAS   = fila.dias;
      SFMONTO  = fila.monto;
      SFESTADO = fila.estado;
      SFTIPBLQ = fila.tipBlq;
      SFDESBLQ = fila.desBlq;
      SFOFICIO = fila.oficio;
      SFUSRBLQ = fila.usrBlq;
      colorDias(fila.dias);
      ind.sflNxtChg = *off;
      ind.errOpc    = *off;
      write SFL01;
    endif;

    exec sql fetch next from cBloqueos into :fila;
  enddo;

  if sqlcode < 0;
    FMSG = 'Error al leer los bloqueos. SQLSTATE ' + sqlstate;
  endif;
  exec sql close cBloqueos;

  // Totales del pie
  FTOTREG = totFilas;
  FTOTMON = totMon;

  ind.sflDspCtl = *on;
  ind.sflEnd    = *on;
  ind.sflDsp    = (rrn > 0);
  CRRN = 1;

  if rrn = 0 and FMSG = *blanks;
    FMSG = 'No hay bloqueos activos para los criterios indicados.';
  elseif totFilas > MAX_SFL;
    FMSG = 'Se muestran los primeros ' + %char(MAX_SFL) + ' de '
         + %char(totFilas) + ' bloqueos. Ajuste los filtros.';
  endif;

  // Guardar filtros aplicados
  filtroAnt.clave = CFKEY;
  filtroAnt.desde = CDESDE;
  filtroAnt.hasta = CHASTA;
  filtroAnt.tipo  = CTIPO;
  filtroAnt.dias  = CDIAS;

end-proc;

// ===========================================================================
// procesarOpciones: lee las opciones del subarchivo (L y 5)
// ===========================================================================
dcl-proc procesarOpciones;

  dcl-s hayError  ind inz(*off);
  dcl-s idDetalle int(20) inz(0);
  dcl-s rrnDet    packed(4 : 0) inz(0);
  dcl-s liberadas int(10);

  cantLib = 0;

  readc SFL01;
  dow not %eof(FBL110D);
    ind.sflNxtChg = *off;
    ind.errOpc    = *off;
    colorDias(SFDIAS);

    select;
      when SFOPC = 'L';
        cantLib += 1;
        idsLib(cantLib) = SFBLQID;
        ind.sflNxtChg = *on;           // conservar la marca si dice No

      when SFOPC = '5';
        if idDetalle = 0;
          idDetalle = SFBLQID;
          rrnDet    = rrn;
        endif;
        SFOPC = *blanks;

      when SFOPC = *blanks;
        // sin opción

      other;
        hayError      = *on;
        ind.errOpc    = *on;
        ind.sflNxtChg = *on;
        CRRN = rrn;
    endsl;

    update SFL01;
    readc SFL01;
  enddo;

  if hayError;
    FMSG = 'Opción no válida. Use 5=Ver detalle o L=Liberar.';
    return;
  endif;

  // Opción 5: detalle (F6 dentro del detalle permite liberar ese bloqueo)
  if idDetalle > 0;
    if mostrarDetalle(idDetalle : rrnDet);
      cargarSubarchivo();
    else;
      CRRN = rrnDet;
    endif;
    return;
  endif;

  // Opción L: confirmar y liberar todas las marcadas
  if cantLib > 0;
    if confirmarLiberacion(cantLib);
      liberadas = liberar();
      if liberadas >= 0;
        mostrarResultado(liberadas);
        cargarSubarchivo();            // nuevo resultado de la consulta
      endif;
    endif;
  endif;

end-proc;

// ===========================================================================
// mostrarDetalle: pantalla FBL120. Devuelve *on si se liberó el bloqueo.
// ===========================================================================
dcl-proc mostrarDetalle;
  dcl-pi *n ind;
    id      int(20) const;
    posSfl  packed(4 : 0) const;
  end-pi;

  dcl-ds det qualified;
    nroCta  char(20);
    tipCta  char(15);
    titular char(40);
    fecBlq  date;
    dias    int(10);
    monto   packed(15 : 2);
    tipBlq  char(3);
    desBlq  char(30);
    oficio  char(20);
    salCon  packed(15 : 2);
    totBlq  packed(15 : 2);
    usrBlq  char(10);
    estado  char(10);
  end-ds;

  dcl-s wId       int(20);
  dcl-s liberadas int(10);

  wId = id;

  exec sql
    select b.NROCTA, c.TIPCTA, c.TITULAR, b.FECBLQ,
           days(current date) - days(b.FECBLQ),
           b.MONTO, b.TIPBLQ, coalesce(t.DESCRIP, ''), b.NROOFI,
           c.SALCON,
           (select coalesce(sum(x.MONTO), 0)
              from FONBLQ x
             where x.NROCTA = b.NROCTA
               and x.ESTADO = 'ACTIVO'),
           b.USRBLQ, b.ESTADO
      into :det
      from FONBLQ b
      join CUENTAS c on c.NROCTA = b.NROCTA
      left join TIPOBLQ t on t.TIPBLQ = b.TIPBLQ
     where b.BLQID = :wId;

  if sqlcode <> 0;
    FMSG = 'No se pudo leer el bloqueo seleccionado. SQLSTATE ' + sqlstate;
    return *off;
  endif;

  DNROCTA  = det.nroCta;
  DTIPCTA  = det.tipCta;
  DTITULAR = det.titular;
  DFECBLQ  = %char(det.fecBlq : *eur);          // dd.mm.aaaa
  DFECBLQ  = %xlate('.' : '/' : DFECBLQ);       // dd/mm/aaaa
  DDIAS    = det.dias;
  DMONTO   = det.monto;
  DTIPBLQ  = det.tipBlq;
  DDESBLQ  = det.desBlq;
  DOFICIO  = det.oficio;
  DSALCON  = det.salCon;
  DTOTBLQ  = det.totBlq;
  DSALDIS  = det.salCon - det.totBlq;
  DUSRBLQ  = det.usrBlq;
  DESTADO  = det.estado;
  DPOS     = posSfl;
  if totFilas > 9999;
    DTOT = 9999;
  else;
    DTOT = totFilas;
  endif;
  DFECHOY  = %xlate('.' : '/' : %char(%date() : *eur));
  DMSG     = *blanks;
  colorDias(det.dias);

  dow *on;
    exfmt DETALLE;
    DMSG = *blanks;

    select;
      when ind.salir;
        fin = *on;
        return *off;

      when ind.cancelar;
        return *off;

      when ind.liberarF6;
        if det.estado <> ESTADO_ACT;
          DMSG = 'El bloqueo ya no está activo.';
          iter;
        endif;
        idsLib(1) = id;
        cantLib   = 1;
        if confirmarLiberacion(1);
          liberadas = liberar();
          if liberadas >= 0;
            mostrarResultado(liberadas);
            return *on;
          endif;
          DMSG = FMSG;
        endif;

      other;
        return *off;                    // Enter vuelve a la lista
    endsl;
  enddo;

  return *off;
end-proc;

// ===========================================================================
// confirmarLiberacion: ventana "Liberar: __ (Si/No)". *on = Si
// ===========================================================================
dcl-proc confirmarLiberacion;
  dcl-pi *n ind;
    cantidad int(10) const;
  end-pi;

  dcl-s resp char(2);

  WCANT = cantidad;
  WRESP = *blanks;
  ind.errResp = *off;

  dow *on;
    exfmt WCONFIRM;
    ind.errResp = *off;

    if ind.cancelar or ind.salir;
      return *off;
    endif;

    resp = %xlate(MINUS : MAYUS : WRESP);
    select;
      when resp = 'SI' or resp = 'S';
        return *on;
      when resp = 'NO' or resp = 'N';
        return *off;
      other;
        ind.errResp = *on;              // pedir de nuevo
    endsl;
  enddo;

  return *off;
end-proc;

// ===========================================================================
// liberar: libera los bloqueos de idsLib(1..cantLib) en una transacción.
// Devuelve la cantidad liberada, o -1 si hubo error (se revierte todo).
// ===========================================================================
dcl-proc liberar;
  dcl-pi *n int(10);
  end-pi;

  dcl-s i      int(10);
  dcl-s wId    int(20);
  dcl-s filas  int(10);
  dcl-s total  int(10) inz(0);

  for i = 1 to cantLib;
    wId = idsLib(i);

    exec sql
      update FONBLQ
         set ESTADO = 'LIBERADO',
             FECLIB = current timestamp,
             USRLIB = session_user
       where BLQID  = :wId
         and ESTADO = 'ACTIVO';

    if sqlcode < 0;
      exec sql rollback;
      FMSG = 'Error al liberar. No se liberó ninguna retención. SQLSTATE '
           + sqlstate;
      return -1;
    endif;

    exec sql get diagnostics :filas = ROW_COUNT;
    total += filas;
  endfor;

  exec sql commit;
  if sqlcode < 0;
    exec sql rollback;
    FMSG = 'Error al confirmar la liberación. SQLSTATE ' + sqlstate;
    return -1;
  endif;

  return total;
end-proc;

// ===========================================================================
// mostrarResultado: ventana "n retenciones liberadas"
// ===========================================================================
dcl-proc mostrarResultado;
  dcl-pi *n;
    cantidad int(10) const;
  end-pi;

  dcl-s texto varchar(28);

  if cantidad = 1;
    texto = '1 retención liberada';
  else;
    texto = %char(cantidad) + ' retenciones liberadas';
  endif;

  // Centrar el texto en la ventana (28 posiciones)
  WMSG = *blanks;
  %subst(WMSG : %div(28 - %len(texto) : 2) + 1) = texto;
  exfmt WMENSAJE;

  if cantidad < cantLib;
    FMSG = %char(cantLib - cantidad)
         + ' retención(es) ya habían sido liberadas por otro usuario.';
  endif;
end-proc;

// ===========================================================================
// colorDias: rojo > 180, amarillo 91-180, verde el resto
// ===========================================================================
dcl-proc colorDias;
  dcl-pi *n;
    dias int(10) value;
  end-pi;

  ind.diasRojo = (dias > DIAS_ROJO);
  ind.diasAmar = (dias > DIAS_AMAR and dias <= DIAS_ROJO);
end-proc;

// ===========================================================================
// filtrosCambiaron: *on si el usuario cambió algún filtro de la cabecera
// ===========================================================================
dcl-proc filtrosCambiaron;
  dcl-pi *n ind;
  end-pi;

  return CFKEY  <> filtroAnt.clave
      or CDESDE <> filtroAnt.desde
      or CHASTA <> filtroAnt.hasta
      or CTIPO  <> filtroAnt.tipo
      or CDIAS  <> filtroAnt.dias;
end-proc;

// ===========================================================================
// validarFiltros: valida fechas (dd/mm/aa) y tipo de bloqueo
// ===========================================================================
dcl-proc validarFiltros;
  dcl-pi *n ind;
  end-pi;

  dcl-s wDesde date;
  dcl-s wHasta date;
  dcl-s existe int(10);
  dcl-s wTipo  char(3);

  if CDESDE <> *blanks;
    test(de) *dmy/ CDESDE;
    if %error;
      ind.errDesde = *on;
      FMSG = 'Fecha "Desde" no válida. Use dd/mm/aa.';
      return *off;
    endif;
    wDesde = %date(CDESDE : *dmy/);
  endif;

  if CHASTA <> *blanks;
    test(de) *dmy/ CHASTA;
    if %error;
      ind.errHasta = *on;
      FMSG = 'Fecha "Hasta" no válida. Use dd/mm/aa.';
      return *off;
    endif;
    wHasta = %date(CHASTA : *dmy/);
  endif;

  if CDESDE <> *blanks and CHASTA <> *blanks and wDesde > wHasta;
    ind.errDesde = *on;
    FMSG = 'La fecha "Desde" no puede ser mayor que "Hasta".';
    return *off;
  endif;

  CTIPO = %xlate(MINUS : MAYUS : CTIPO);
  if CTIPO = *blanks;
    CTIPO = '*ALL';
  endif;
  if CTIPO <> '*ALL';
    wTipo = CTIPO;
    exec sql select count(*) into :existe
               from TIPOBLQ
              where TIPBLQ = :wTipo;
    if existe = 0;
      ind.errTipo = *on;
      FMSG = 'Tipo de bloqueo no existe. Use *ALL o un código válido.';
      return *off;
    endif;
  endif;

  return *on;
end-proc;

// ===========================================================================
// limpiarErroresFiltro
// ===========================================================================
dcl-proc limpiarErroresFiltro;
  ind.errDesde = *off;
  ind.errHasta = *off;
  ind.errTipo  = *off;
end-proc;
