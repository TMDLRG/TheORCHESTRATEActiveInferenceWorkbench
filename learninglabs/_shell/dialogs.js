/* Shared dialog focus management for the Learning Shell (issue #64).
   Inlined as its own <script> after the Shell block in every sim (keep the copies identical).
   #lsPanel and #lsPickerOverlay are aria-modal: when one opens, move focus into it, keep Tab /
   Shift+Tab inside, and give focus back to the opener when it closes. */
(function(){
  var SEL = 'a[href],button,input,select,textarea,[tabindex]';
  var dlgs = ['lsPanel','lsPickerOverlay'].map(function(id){ return document.getElementById(id); }).filter(Boolean);
  var opener = {}, wasOpen = {};
  function isOpen(d){ return d.classList.contains('on'); }
  function focusables(d){
    return Array.prototype.slice.call(d.querySelectorAll(SEL)).filter(function(el){ return !el.disabled && !el.hidden && el.getAttribute('tabindex') !== '-1'; });
  }
  function sync(d){
    var open = isOpen(d);
    if (open && !wasOpen[d.id]) {
      wasOpen[d.id] = true;
      opener[d.id] = document.activeElement;
      if (!d.hasAttribute('tabindex')) d.setAttribute('tabindex', '-1');
      var f = focusables(d);
      var first = d.id === 'lsPanel' ? (document.getElementById('lsPanelClose') || f[0]) : f[0];
      (first || d).focus();
    } else if (!open && wasOpen[d.id]) {
      wasOpen[d.id] = false;
      var o = opener[d.id]; opener[d.id] = null;
      if (o && o !== document.body && o.focus) o.focus();
    }
  }
  dlgs.forEach(function(d){
    new MutationObserver(function(){ sync(d); }).observe(d, { attributes: true, attributeFilter: ['class'] });
    sync(d);
  });
  document.addEventListener('keydown', function(e){
    if (e.key !== 'Tab') return;
    var open = dlgs.filter(isOpen), d = open[open.length - 1];
    if (!d) return;
    var f = focusables(d);
    if (!f.length) { e.preventDefault(); d.focus(); return; }
    var i = f.indexOf(document.activeElement);
    if (e.shiftKey && i <= 0) { e.preventDefault(); f[f.length - 1].focus(); }
    else if (!e.shiftKey && (i === -1 || i === f.length - 1)) { e.preventDefault(); f[0].focus(); }
  });
})();
